import 'package:PiliPlus/plugin/pl_player/utils/stall_counter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Duration now;
  late StallCounter counter;

  setUp(() {
    now = const Duration(minutes: 10);
    counter = StallCounter(clock: () => now);
  });

  void wait(double seconds) =>
      now += Duration(milliseconds: (seconds * 1000).round());

  bool buffering({int at = 60, int of = 600}) => counter.onBuffering(
    position: Duration(seconds: at),
    duration: Duration(seconds: of),
  );

  test('three stalls within 45 s ask for a lower quality, then start over', () {
    expect(buffering(), isFalse);
    wait(10);
    expect(buffering(), isFalse);
    wait(10);
    expect(buffering(), isTrue);
    wait(1);
    expect(buffering(), isFalse);
  });

  test('stalls spread over a longer time do not', () {
    for (var i = 0; i < 10; i++) {
      expect(buffering(), isFalse);
      wait(23);
    }
  });

  test('buffering caused by seeking is not a stall', () {
    for (var i = 0; i < 10; i++) {
      counter.onSeek();
      wait(0.02);
      expect(buffering(), isFalse);
      wait(3);
    }
  });

  test('a seek does not hide the stalls that follow it', () {
    counter.onSeek();
    wait(0.02);
    expect(buffering(), isFalse);
    for (final last in [false, false, true]) {
      wait(5);
      expect(buffering(), last);
    }
  });

  test('neither opening a stream nor reaching the end is a stall', () {
    for (var i = 0; i < 5; i++) {
      expect(buffering(at: 0), isFalse);
      expect(buffering(at: 20, of: 20), isFalse);
      wait(1);
    }
    // the length is not known yet: judged by the position alone
    expect(buffering(at: 5, of: 0), isFalse);
    expect(buffering(at: 5, of: 0), isFalse);
    expect(buffering(at: 5, of: 0), isTrue);
  });

  test('another video starts from zero', () {
    buffering();
    buffering();
    counter.reset();
    expect(buffering(), isFalse);
  });
}
