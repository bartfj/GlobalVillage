import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/app_strings.dart';
import '../../app/providers.dart';
import '../../core/services/diagnostic_uploader.dart';
import 'feedback_screenshot.dart';

/// 侧栏「反馈问题」。说明可空，发送时附上最近诊断日志。
Future<void> showFeedbackDialog(BuildContext context, WidgetRef ref) {
  final s = ref.read(stringsProvider);
  final pick = ref.read(feedbackScreenshotPickerProvider);
  final uploader = ref.read(diagnosticUploaderProvider);
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _FeedbackDialog(
      s: s,
      pick: pick,
      submit: uploader.submitFeedback,
      flush: () => uploader.flushPending(userInitiated: true),
      discardAll: uploader.discardAllPending,
      pendingCount: () => uploader.pendingCount,
      onPendingChanged: () {
        ref.read(pendingFeedbackTickProvider.notifier).state++;
      },
    ),
  );
}

enum _FeedbackStatus { editing, picking, submitting, sent, queued, retrying }

class _FeedbackDialog extends StatefulWidget {
  const _FeedbackDialog({
    required this.s,
    required this.pick,
    required this.submit,
    required this.flush,
    required this.discardAll,
    required this.pendingCount,
    required this.onPendingChanged,
  });

  final S s;
  final Future<Uint8List?> Function() pick;
  final Future<bool> Function({required String note, Uint8List? screenshot})
  submit;
  final Future<FeedbackFlushResult> Function() flush;
  final Future<void> Function() discardAll;
  final int Function() pendingCount;
  final VoidCallback onPendingChanged;

  @override
  State<_FeedbackDialog> createState() => _FeedbackDialogState();
}

class _FeedbackDialogState extends State<_FeedbackDialog> {
  final _controller = TextEditingController();
  Uint8List? _screenshot;
  String? _error;
  String? _queueReason;
  _FeedbackStatus _status = _FeedbackStatus.editing;

  bool get _busy =>
      _status == _FeedbackStatus.picking ||
      _status == _FeedbackStatus.submitting ||
      _status == _FeedbackStatus.retrying;

  void _start(_FeedbackStatus status) {
    FocusScope.of(context).unfocus();
    setState(() {
      _status = status;
      _error = null;
    });
  }

  Future<void> _pick() async {
    if (_busy) return;
    _start(_FeedbackStatus.picking);
    try {
      final screenshot = await widget.pick();
      if (mounted && screenshot != null) {
        setState(() => _screenshot = screenshot);
      }
    } catch (_) {
      if (mounted) setState(() => _error = widget.s.feedbackScreenshotError);
    } finally {
      if (mounted) setState(() => _status = _FeedbackStatus.editing);
    }
  }

  Future<void> _send() async {
    if (_busy) return;
    _start(_FeedbackStatus.submitting);
    try {
      final sent = await widget.submit(
        note: _controller.text,
        screenshot: _screenshot,
      );
      widget.onPendingChanged();
      if (mounted) {
        setState(() {
          _status = sent ? _FeedbackStatus.sent : _FeedbackStatus.queued;
          _queueReason = null;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _status = _FeedbackStatus.editing;
          _error = widget.s.feedbackSendFailed;
        });
      }
    }
  }

  Future<void> _retry() async {
    if (_busy) return;
    _start(_FeedbackStatus.retrying);
    try {
      final result = await widget.flush();
      widget.onPendingChanged();
      if (!mounted) return;
      setState(() {
        if (result.allSent) {
          _status = _FeedbackStatus.sent;
          _queueReason = null;
        } else {
          _status = _FeedbackStatus.queued;
          _queueReason = result.lastError;
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _status = _FeedbackStatus.queued;
          _error = widget.s.feedbackSendFailed;
        });
      }
    }
  }

  Future<void> _discard() async {
    if (_busy) return;
    await widget.discardAll();
    widget.onPendingChanged();
    if (mounted) Navigator.of(context).pop();
  }

  void _showScreenshot(Uint8List screenshot) {
    showDialog<void>(
      context: context,
      builder: (_) => Dialog.fullscreen(
        child: Scaffold(
          appBar: AppBar(
            leading: const CloseButton(),
            title: Text(widget.s.feedbackScreenshot),
          ),
          body: SizedBox.expand(
            child: InteractiveViewer(child: Image.memory(screenshot)),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
    );
    final statusTitle = switch (_status) {
      _FeedbackStatus.submitting || _FeedbackStatus.retrying =>
        s.feedbackSubmitting,
      _FeedbackStatus.sent => s.feedbackSent,
      _FeedbackStatus.queued => s.feedbackUnconfirmed,
      _ => null,
    };
    if (statusTitle != null) {
      final submitting =
          _status == _FeedbackStatus.submitting ||
          _status == _FeedbackStatus.retrying;
      return PopScope(
        canPop: !submitting,
        child: AlertDialog(
          scrollable: true,
          shape: shape,
          title: Semantics(liveRegion: true, child: Text(statusTitle)),
          content: switch (_status) {
            _FeedbackStatus.submitting || _FeedbackStatus.retrying =>
              const LinearProgressIndicator(),
            _FeedbackStatus.queued => Text(
              s.feedbackFailureHint(_queueReason),
            ),
            _ => null,
          },
          actions: submitting
              ? null
              : [
                  if (_status == _FeedbackStatus.queued) ...[
                    TextButton(
                      onPressed: _discard,
                      child: Text(s.feedbackDiscardPending),
                    ),
                    TextButton(
                      onPressed: _retry,
                      child: Text(s.feedbackRetry),
                    ),
                  ],
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(s.done),
                  ),
                ],
        ),
      );
    }
    final screenshot = _screenshot;
    final error = _error;
    final pending = widget.pendingCount();
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        scrollable: true,
        shape: shape,
        title: Text(s.feedbackRow),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (pending > 0) ...[
              Text(s.feedbackPendingBanner),
              const SizedBox(height: 4),
              Text(s.feedbackPendingCount(pending)),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: _busy ? null : _retry,
                  child: Text(s.feedbackRetry),
                ),
              ),
              const SizedBox(height: 8),
            ],
            TextField(
              controller: _controller,
              enabled: !_busy,
              maxLength: 500,
              maxLines: 4,
              decoration: InputDecoration(hintText: s.feedbackHint),
            ),
            if (screenshot == null)
              TextButton.icon(
                onPressed: _busy ? null : _pick,
                icon: const Icon(Icons.photo_library_outlined),
                label: Text(s.feedbackAddScreenshot),
              )
            else ...[
              Tooltip(
                message: s.feedbackPreviewScreenshot,
                child: InkWell(
                  onTap: _busy ? null : () => _showScreenshot(screenshot),
                  child: Image.memory(
                    screenshot,
                    height: 112,
                    fit: BoxFit.contain,
                    semanticLabel: s.feedbackScreenshot,
                  ),
                ),
              ),
              Wrap(
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: _busy ? null : _pick,
                    child: Text(s.feedbackReplaceScreenshot),
                  ),
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => setState(() {
                            _screenshot = null;
                            _error = null;
                          }),
                    child: Text(s.feedbackRemoveScreenshot),
                  ),
                ],
              ),
            ],
            if (error != null)
              Semantics(
                liveRegion: true,
                child: Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (_busy) const LinearProgressIndicator(),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: Text(s.feedbackCancel),
          ),
          TextButton(
            onPressed: _busy ? null : _send,
            child: Text(s.feedbackSend),
          ),
        ],
      ),
    );
  }
}
