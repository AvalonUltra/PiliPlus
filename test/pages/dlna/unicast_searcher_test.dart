@TestOn('mac-os')
library;

import 'dart:io';

import 'package:PiliPlus/pages/dlna/unicast_searcher.dart';
import 'package:flutter_test/flutter_test.dart';

int ip(String address) =>
    address.split('.').fold(0, (value, part) => value << 8 | int.parse(part));

/// A television that is in no multicast group: it only hears what is sent to
/// its own address.
class FakeTv {
  FakeTv._(this._ssdp, this._http);

  static Future<FakeTv> start() async {
    final loopback = InternetAddress.loopbackIPv4;
    final tv = FakeTv._(
      await RawDatagramSocket.bind(loopback, 0),
      await HttpServer.bind(loopback, 0),
    );
    tv._http.listen((request) {
      request.response
        ..headers.contentType = ContentType('text', 'xml', charset: 'utf-8')
        ..write(_description)
        ..close();
    });
    tv._ssdp.listen((event) {
      if (event != RawSocketEvent.read) return;
      final datagram = tv._ssdp.receive();
      if (datagram == null) return;
      final request = String.fromCharCodes(datagram.data);
      tv.questions.add(request);
      if (!tv.answers) return;
      final target = RegExp(r'ST: (\S+)').firstMatch(request)![1];
      tv._ssdp.send(
        'HTTP/1.1 200 OK\r\n'
                'CACHE-CONTROL: max-age=1800\r\n'
                'LOCATION: http://127.0.0.1:${tv._http.port}/description.xml\r\n'
                'ST: $target\r\n'
                'USN: uuid:test-tv::$target\r\n\r\n'
            .codeUnits,
        datagram.address,
        datagram.port,
      );
    });
    return tv;
  }

  static const _description = '''
<?xml version="1.0"?>
<root xmlns="urn:schemas-upnp-org:device-1-0">
  <device>
    <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
    <friendlyName>Test TV</friendlyName>
    <serviceList>
      <service>
        <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
        <serviceId>urn:upnp-org:serviceId:AVTransport</serviceId>
        <controlURL>/AVTransport/control</controlURL>
      </service>
    </serviceList>
  </device>
</root>''';

  final RawDatagramSocket _ssdp;
  final HttpServer _http;
  final questions = <String>[];
  bool answers = true;

  int get port => _ssdp.port;
  String get url => 'http://127.0.0.1:${_http.port}';

  void close() {
    _ssdp.close();
    _http.close(force: true);
  }
}

void main() {
  group('addresses to ask', () {
    List<int> hosts(String address, String netmask) =>
        UnicastSearcher.hostsOf(ip(address), ip(netmask));

    test('everything in a home network except this device', () {
      final home = hosts('192.168.1.7', '255.255.255.0');
      expect(home, hasLength(253));
      expect(home.first, ip('192.168.1.1'));
      expect(home.last, ip('192.168.1.254'));
      expect(home, isNot(contains(ip('192.168.1.7'))));

      expect(hosts('172.20.10.1', '255.255.255.240'), hasLength(13));
      // the default of some home mesh routers
      expect(hosts('192.168.68.105', '255.255.252.0'), hasLength(1021));
    });

    test('none in a campus or hotel network', () {
      expect(hosts('10.1.2.3', '255.255.248.0'), isEmpty);
      expect(hosts('10.1.2.3', '255.248.0.0'), isEmpty);
      expect(hosts('10.1.2.3', '255.0.0.0'), isEmpty);
      // small, but public or shared by a provider
      expect(hosts('100.64.1.2', '255.255.255.0'), isEmpty);
      expect(hosts('203.0.113.9', '255.255.255.0'), isEmpty);
      expect(hosts('172.32.0.9', '255.255.255.0'), isEmpty);
    });

    test('none on a point-to-point link', () {
      expect(hosts('10.1.2.3', '255.255.255.255'), isEmpty);
      expect(hosts('10.1.2.3', '255.255.255.254'), isEmpty);
    });
  });

  group('search', () {
    late FakeTv tv;
    late UnicastSearcher searcher;

    setUp(() async {
      tv = await FakeTv.start();
      searcher = UnicastSearcher.at([ip('127.0.0.1')], tv.port);
    });

    tearDown(() {
      searcher.stop();
      tv.close();
    });

    test('finds a device that is only reachable directly', () async {
      final manager = await searcher.start();
      final devices = await manager.devices.stream.first.timeout(
        const Duration(seconds: 5),
      );

      final device = devices.values.single;
      expect(device.info.friendlyName, 'Test TV');
      expect(
        device.controlURL('AVTransport'),
        '${tv.url}/AVTransport/control',
      );
      expect(tv.questions.first, startsWith('M-SEARCH * HTTP/1.1\r\n'));
      expect(tv.questions.first, contains('MAN: "ssdp:discover"\r\n'));
      expect(tv.questions.first, endsWith('\r\n\r\n'));
    });

    test('asks again until stopped, then ends the list of devices', () async {
      tv.answers = false;
      final manager = await searcher.start();
      final done = manager.devices.stream.drain<void>();
      await Future<void>.delayed(const Duration(milliseconds: 4500));
      expect(tv.questions, hasLength(4), reason: 'three at first, then one');

      searcher.stop();
      await done.timeout(const Duration(seconds: 1));
      await Future<void>.delayed(const Duration(milliseconds: 4500));
      expect(tv.questions, hasLength(4));
    });

    test('can be started again right after stopping', () async {
      await searcher.start();
      searcher.stop();
      final manager = await searcher.start();
      final devices = await manager.devices.stream.first.timeout(
        const Duration(seconds: 5),
      );
      expect(devices, hasLength(1));
    });
  });
}
