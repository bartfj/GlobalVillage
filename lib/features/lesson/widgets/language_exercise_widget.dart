import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../../core/services/tts_service.dart';
import '../../../data/models/course.dart';
import '../../../data/models/learning_language.dart';

/// 中文输入题按答案脚本选择辅助键：汉字题走系统 IME，拼音题保留声调芯片。
enum ChineseInputScript { hanzi, pinyin }

final _hanziInAnswer = RegExp(r'[\u4e00-\u9fff]');

ChineseInputScript chineseInputScriptFor(String answer) =>
    _hanziInAnswer.hasMatch(answer)
    ? ChineseInputScript.hanzi
    : ChineseInputScript.pinyin;

class LanguageExerciseWidget extends ConsumerStatefulWidget {
  const LanguageExerciseWidget({
    super.key,
    required this.exercise,
    required this.enabled,
    required this.checked,
    required this.answer,
    required this.onChanged,
    this.promptAction,
  });
  final Exercise exercise;
  final bool enabled;
  final bool checked;
  final String answer;
  final ValueChanged<String> onChanged;

  /// 题干右侧的附加操作（如参考发音按钮）
  final Widget? promptAction;

  @override
  ConsumerState<LanguageExerciseWidget> createState() =>
      _LanguageExerciseWidgetState();
}

class _LanguageExerciseWidgetState
    extends ConsumerState<LanguageExerciseWidget> {
  final _input = TextEditingController();
  late final List<int> _bank;
  final _selected = <int>[];

  @override
  void initState() {
    super.initState();
    _bank = List.generate(widget.exercise.tokens.length, (i) => i)
      ..shuffle(Random(widget.exercise.id.hashCode));
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  TextStyle get _targetStyle => TextStyle(
    fontSize: 20,
    fontFamily: widget.exercise.language == LearningLanguage.sanskrit
        ? 'Sanskrit'
        : null,
  );

  /// 普通键盘打不出的字符，点按插入光标处。
  static const _sanskritChars = [
    'ā',
    'ī',
    'ū',
    'ṛ',
    'ṅ',
    'ñ',
    'ṭ',
    'ḍ',
    'ṇ',
    'ś',
    'ṣ',
    'ṃ',
    'ḥ',
  ];
  static const _chineseChars = [
    'ā',
    'á',
    'ǎ',
    'à',
    'ē',
    'é',
    'ě',
    'è',
    'ī',
    'í',
    'ǐ',
    'ì',
    'ō',
    'ó',
    'ǒ',
    'ò',
    'ū',
    'ú',
    'ǔ',
    'ù',
    'ǖ',
    'ǘ',
    'ǚ',
    'ǜ',
  ];

  bool get _chineseHanziAnswer =>
      widget.exercise.language == LearningLanguage.chinese &&
      chineseInputScriptFor(widget.exercise.answer) == ChineseInputScript.hanzi;

  List<String> get _specialChars {
    if (widget.exercise.language == LearningLanguage.sanskrit) {
      return _sanskritChars;
    }
    if (widget.exercise.language == LearningLanguage.chinese &&
        !_chineseHanziAnswer) {
      return _chineseChars;
    }
    return const [];
  }

  void _insertChar(String char) {
    final text = _input.text;
    final selection = _input.selection;
    final start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;
    final next = text.replaceRange(start, end, char);
    _input.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: start + char.length),
    );
    widget.onChanged(next);
  }

  void _pick(int index, bool selected) {
    setState(() {
      if (selected) {
        _selected.remove(index);
        _bank.add(index);
      } else {
        _bank.remove(index);
        _selected.add(index);
      }
    });
    widget.onChanged(
      _selected
          .map((i) => widget.exercise.tokens[i])
          .join(widget.exercise.tokenSeparator),
    );
  }

  Future<void> _playPronunciation() async {
    final ok = await ref.read(ttsServiceProvider).speakExercise(widget.exercise);
    if (!mounted || ok) return;
    final s = ref.read(stringsProvider);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(s.audioPlaybackFailed(widget.exercise.language)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final ex = widget.exercise;
    final canPlay = TtsService.speakableText(ex) != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                ex.prompt,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            if (widget.promptAction != null) widget.promptAction!,
            if (canPlay)
              IconButton(
                onPressed: _playPronunciation,
                tooltip: s.playPronunciation,
                icon: const Icon(Icons.volume_up_rounded),
              ),
          ],
        ),
        const SizedBox(height: 16),
        if (ex.support != null) ...[
          Text(ex.support!, style: _targetStyle),
          const SizedBox(height: 16),
        ],
        if (ex.type == ExerciseType.translateChoice)
          for (var i = 0; i < ex.options.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  alignment: Alignment.centerLeft,
                  padding: const EdgeInsets.all(14),
                  backgroundColor: widget.answer == ex.options[i]
                      ? Theme.of(context).colorScheme.primaryContainer
                      : null,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                onPressed: widget.enabled
                    ? () => widget.onChanged(ex.options[i])
                    : null,
                child: Text(ex.options[i], style: _targetStyle),
              ),
            )
        else if (ex.type == ExerciseType.wordBank) ...[
          Container(
            constraints: const BoxConstraints(minHeight: 80),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              border: Border.all(color: Colors.grey),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final i in _selected)
                  InputChip(
                    label: Text(ex.tokens[i], style: _targetStyle),
                    onPressed: widget.enabled ? () => _pick(i, true) : null,
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final i in _bank)
                ActionChip(
                  label: Text(ex.tokens[i], style: _targetStyle),
                  onPressed: widget.enabled ? () => _pick(i, false) : null,
                ),
            ],
          ),
        ] else ...[
          TextField(
            controller: _input,
            enabled: widget.enabled,
            minLines: 1,
            maxLines: 4,
            keyboardType: TextInputType.text,
            // 汉字题需系统中文输入法组字；关建议常会锁在拉丁键盘。
            autocorrect: false,
            enableSuggestions: _chineseHanziAnswer,
            style: _targetStyle,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              labelText: ex.language == LearningLanguage.chinese
                  ? (_chineseHanziAnswer
                        ? s.scriptLabelsHanziOnly
                        : s.scriptLabelsPinyin)
                  : s.scriptLabelsIast,
              helperText: ex.language == LearningLanguage.chinese
                  ? (_chineseHanziAnswer
                        ? s.hanziKeyboardHint
                        : s.pinyinKeyboardHint)
                  : s.iastKeyboardHint,
            ),
            onChanged: widget.onChanged,
          ),
          if (_specialChars.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final char in _specialChars)
                  ActionChip(
                    label: Text(char),
                    visualDensity: VisualDensity.compact,
                    onPressed: widget.enabled ? () => _insertChar(char) : null,
                  ),
              ],
            ),
          ],
        ],
      ],
    );
  }
}
