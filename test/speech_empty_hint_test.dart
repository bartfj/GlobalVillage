import 'package:english_village/features/lesson/widgets/speaking_widget.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('网络类错误给出可行动的网络提示', () {
    expect(
      speechEmptyHint('error_network_timeout'),
      contains('网络'),
    );
    expect(speechEmptyHint('error_network'), contains('网络'));
  });

  test('识别超时给出超时提示', () {
    expect(
      speechEmptyHint('error_speech_timeout'),
      contains('超时'),
    );
  });

  test('其他空结果保留原来的没听清提示', () {
    expect(speechEmptyHint(null), contains('没听清'));
    expect(speechEmptyHint('error_no_match'), contains('没听清'));
  });
}
