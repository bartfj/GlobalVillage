import 'package:english_village/features/lesson/widgets/language_exercise_widget.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('答案含汉字时按汉字输入，不挂拼音声调键', () {
    expect(chineseInputScriptFor('你好'), ChineseInputScript.hanzi);
    expect(chineseInputScriptFor('妈妈'), ChineseInputScript.hanzi);
    expect(chineseInputScriptFor('一碗米饭'), ChineseInputScript.hanzi);
  });

  test('答案是拼音或拉丁转写时保留拼音辅助键', () {
    expect(chineseInputScriptFor('nǐ hǎo'), ChineseInputScript.pinyin);
    expect(chineseInputScriptFor('mā'), ChineseInputScript.pinyin);
    expect(chineseInputScriptFor('ma4'), ChineseInputScript.pinyin);
  });
}
