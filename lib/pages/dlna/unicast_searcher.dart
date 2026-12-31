import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data' show Uint8List;

import 'package:dlna_dart/dlna.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

/// 当前网络下无法搜索,[message] 直接显示给用户。
class SearchUnavailable implements Exception {
  const SearchUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// iOS 上的投屏设备搜索:逐个询问同一网段里的地址。
///
/// 通用的做法([DLNAManager])是向 239.255.255.250 发组播,但 iOS 14 起收发组播
/// 都要有 Apple 单独批准的权限(com.apple.developer.networking.multicast),自签
/// 安装的包没有,发送时直接报 "No route to host"。单播不需要这个权限,只需要用户
/// 允许访问“本地网络”,而 UPnP 设备同样会应答直接发给它的 M-SEARCH。
///
/// 没有使用 dart:io 的 RawDatagramSocket:任何一次发送出错它都会关闭套接字,而网段
/// 里不存在的地址必然出错(Host is down),之后就收不到应答了。
class UnicastSearcher extends DLNAManager {
  UnicastSearcher() : _fixedHosts = null, _port = DLNAManager.UPNP_PORT;

  @visibleForTesting
  UnicastSearcher.at(List<int> hosts, this._port) : _fixedHosts = hosts;

  final List<int>? _fixedHosts;
  final int _port;

  /// 只在家用局域网(私有地址,不超过 /22 的 1022 个)里逐个询问;eero、TP-Link
  /// Deco 等家用路由器默认就是 /22。校园网、酒店等大网络里既问不过来,也不该去
  /// 打扰别人的设备。
  static const _maxHosts = 1022;

  static const _interval = Duration(seconds: 4);
  static const _pollInterval = Duration(milliseconds: 100);

  DeviceManager? _manager;
  Timer? _sweepTimer;
  Timer? _pollTimer;
  int _fd = -1;
  int _round = 0;

  @override
  Future<DeviceManager> start({dynamic reusePort = false}) async {
    stop();
    final hosts = _fixedHosts ?? _localHosts();
    _fd = _socket(_afInet, _sockDgram, 0);
    if (_fd < 0) throw const SearchUnavailable('搜索设备失败，请稍后重试');
    final manager = _manager = DeviceManager();
    _round = 0;
    _sweep(manager, hosts);
    _sweepTimer = Timer.periodic(_interval, (_) => _sweep(manager, hosts));
    _pollTimer = Timer.periodic(_pollInterval, (_) => _receive(manager));
    return manager;
  }

  @override
  void stop() {
    _sweepTimer?.cancel();
    _sweepTimer = null;
    _pollTimer?.cancel();
    _pollTimer = null;
    if (_fd >= 0) {
      _close(_fd);
      _fd = -1;
    }
    _manager?.dispose();
    _manager = null;
  }

  Future<void> _sweep(DeviceManager manager, List<int> hosts) async {
    const renderer = 'urn:schemas-upnp-org:device:MediaRenderer:1';
    const avTransport = 'urn:schemas-upnp-org:service:AVTransport:1';
    final targets = switch (_round++) {
      0 => const ['ssdp:all', renderer, avTransport],
      final round when round.isOdd => const [renderer],
      _ => const [avTransport],
    };
    // 一种问完所有地址再问下一种:系统为还没查到 MAC 地址的主机暂存的包有上限
    for (final target in targets) {
      final packet = ascii.encode(
        'M-SEARCH * HTTP/1.1\r\n'
        'HOST: ${DLNAManager.UPNP_IP_V4}:${DLNAManager.UPNP_PORT}\r\n'
        'MAN: "ssdp:discover"\r\n'
        'MX: 1\r\n'
        'ST: $target\r\n\r\n',
      );
      for (var i = 0; i < hosts.length; i += 32) {
        // 等待期间可能已经停止,或重新开始了一次搜索
        if (!identical(manager, _manager)) return;
        _send(packet, hosts.skip(i).take(32));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }
  }

  void _send(Uint8List packet, Iterable<int> hosts) {
    using((arena) {
      final data = arena<Uint8>(packet.length)
        ..asTypedList(packet.length).setAll(0, packet);
      final address = arena<Uint8>(_sockaddrLength);
      for (final host in hosts) {
        _writeAddress(address, host, _port);
        // 地址不存在、用户还没有允许访问本地网络时会出错,下一轮再试
        _sendto(
          _fd,
          data,
          packet.length,
          _msgDontWait,
          address,
          _sockaddrLength,
        );
      }
    });
  }

  void _receive(DeviceManager manager) {
    const size = 4096;
    using((arena) {
      final buffer = arena<Uint8>(size);
      while (_fd >= 0) {
        final length = _recv(_fd, buffer, size, _msgDontWait);
        if (length <= 0) break;
        manager.onMessage(
          String.fromCharCodes(buffer.asTypedList(length)).trim(),
        );
      }
    });
  }

  static List<int> _localHosts() {
    final networks = _localNetworks();
    if (networks.isEmpty) {
      throw const SearchUnavailable('请先连接 Wi-Fi，再搜索投屏设备');
    }
    final hosts = {
      for (final (address, netmask) in networks) ...hostsOf(address, netmask),
    };
    if (hosts.isEmpty) {
      throw const SearchUnavailable(
        '在当前网络（如校园网、酒店 Wi-Fi）中无法搜索投屏设备，请使用家用 Wi-Fi',
      );
    }
    return hosts.toList();
  }

  /// 网段里除本机以外的地址,不是家用局域网时返回空。
  @visibleForTesting
  static List<int> hostsOf(int address, int netmask) {
    final isPrivate =
        address >> 24 == 10 || // 10.0.0.0/8
        address >> 20 == 0xAC1 || // 172.16.0.0/12
        address >> 16 == 0xC0A8; // 192.168.0.0/16
    final size = (~netmask & 0xFFFFFFFF) + 1;
    if (!isPrivate || size < 4 || size - 2 > _maxHosts) return const [];
    final network = address & netmask;
    return [
      for (var host = network + 1; host < network + size - 1; host++)
        if (host != address) host,
    ];
  }

  /// Wi-Fi 和本机热点的 (地址, 掩码),不含蜂窝网络(pdp_ip)和 VPN(utun、ipsec)。
  static List<(int, int)> _localNetworks() => using((arena) {
    final head = arena<Pointer<_IfAddrs>>();
    if (_getifaddrs(head) != 0) return const [];
    try {
      final networks = <(int, int)>[];
      for (var p = head.value; p != nullptr; p = p.ref.next) {
        final entry = p.ref;
        final name = entry.name.toDartString();
        if (!name.startsWith('en') && !name.startsWith('bridge')) continue;
        final address = entry.address;
        if (entry.flags & _iffUp == 0 ||
            address == nullptr ||
            entry.netmask == nullptr ||
            address[1] != _afInet) {
          continue;
        }
        final ip = _readAddress(address);
        // 169.254 开头的是没有分配到地址
        if (ip >> 16 == 0xA9FE) continue;
        networks.add((ip, _readAddress(entry.netmask)));
      }
      return networks;
    } finally {
      _freeifaddrs(head.value);
    }
  });

  /// sockaddr_in:长度、地址族、端口(2)、地址(4),均为网络字节序。
  /// 掩码的结构体可能省略末尾的零,要以长度字段为准。
  static int _readAddress(Pointer<Uint8> sockaddr) {
    var ip = 0;
    for (var i = 4; i < 8; i++) {
      ip = ip << 8 | (i < sockaddr[0] ? sockaddr[i] : 0);
    }
    return ip;
  }

  static void _writeAddress(Pointer<Uint8> sockaddr, int ip, int port) {
    sockaddr
      ..[0] = _sockaddrLength
      ..[1] = _afInet
      ..[2] = port >> 8
      ..[3] = port & 0xFF;
    for (var i = 0; i < 4; i++) {
      sockaddr[4 + i] = ip >> (24 - 8 * i) & 0xFF;
    }
  }
}

// 以下常量和结构体只适用于 iOS 与 macOS
const _afInet = 2;
const _sockDgram = 2;
const _msgDontWait = 0x80;
const _iffUp = 1;
const _sockaddrLength = 16;

final class _IfAddrs extends Struct {
  external Pointer<_IfAddrs> next;
  external Pointer<Utf8> name;
  @UnsignedInt()
  external int flags;
  external Pointer<Uint8> address;
  external Pointer<Uint8> netmask;
  external Pointer<Uint8> destination;
  external Pointer<Void> data;
}

final _libc = DynamicLibrary.process();

final _socket = _libc
    .lookupFunction<Int Function(Int, Int, Int), int Function(int, int, int)>(
      'socket',
    );

final _close = _libc.lookupFunction<Int Function(Int), int Function(int)>(
  'close',
);

final _sendto = _libc
    .lookupFunction<
      IntPtr Function(Int, Pointer<Uint8>, Size, Int, Pointer<Uint8>, Uint32),
      int Function(int, Pointer<Uint8>, int, int, Pointer<Uint8>, int)
    >('sendto');

final _recv = _libc
    .lookupFunction<
      IntPtr Function(Int, Pointer<Uint8>, Size, Int),
      int Function(int, Pointer<Uint8>, int, int)
    >('recv');

final _getifaddrs = _libc
    .lookupFunction<
      Int Function(Pointer<Pointer<_IfAddrs>>),
      int Function(Pointer<Pointer<_IfAddrs>>)
    >('getifaddrs');

final _freeifaddrs = _libc
    .lookupFunction<
      Void Function(Pointer<_IfAddrs>),
      void Function(Pointer<_IfAddrs>)
    >('freeifaddrs');
