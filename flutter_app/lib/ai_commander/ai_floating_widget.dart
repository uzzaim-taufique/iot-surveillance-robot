import 'dart:async';

import 'package:flutter/material.dart';

import 'ai_service.dart';

/// Opens a screen chosen by the AI Commander, with its filter fields.
typedef AiNavigate = void Function(String screen, Map<String, dynamic> fields);

/// Floating button that opens the AI Commander panel (typed or spoken requests).
class AiFloatingWidget extends StatefulWidget {
  const AiFloatingWidget({super.key, required this.service, required this.onNavigate});

  final AiService service;
  final AiNavigate onNavigate;

  @override
  State<AiFloatingWidget> createState() => _AiFloatingWidgetState();
}

class _AiFloatingWidgetState extends State<AiFloatingWidget> {
  final _query = TextEditingController();
  bool _open = false;
  bool _busy = false;
  bool _listening = false;
  String _reply = 'Ask for a screen, e.g. "show running records from today" '
      'or "open the robot camera".';

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _run(Future<AiCommand> Function() request, {bool voice = false}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _listening = voice;
      _reply = voice ? 'Listening on the AI server microphone…' : 'Thinking…';
    });
    try {
      final command = await request();
      if (!mounted) return;
      setState(() {
        _reply = [
          if (voice && command.query.isNotEmpty) '“${command.query}”',
          command.reply,
        ].join('\n');
      });
      final screen = command.screen;
      if (command.success && screen != null) {
        widget.onNavigate(screen, command.fields);
      }
    } on AiException catch (error) {
      if (mounted) setState(() => _reply = error.message);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _listening = false;
        });
      }
    }
  }

  void _submit() {
    final text = _query.text.trim();
    if (text.isEmpty) return;
    _query.clear();
    unawaited(_run(() => widget.service.ask(text)));
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (_open)
          Container(
            width: 360,
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFF152033),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.tealAccent.withAlpha(90)),
              boxShadow: const [BoxShadow(blurRadius: 18, color: Colors.black54)],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'AI COMMANDER',
                  style: TextStyle(
                    color: Colors.tealAccent,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1.5,
                  ),
                ),
                const SizedBox(height: 10),
                Text(_reply, style: const TextStyle(color: Colors.white70)),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _query,
                        enabled: !_busy,
                        decoration: const InputDecoration(
                          hintText: 'Type a request',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        onSubmitted: (_) => _submit(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      tooltip: 'Send',
                      onPressed: _busy ? null : _submit,
                      icon: const Icon(Icons.send),
                    ),
                    IconButton(
                      tooltip: 'Speak (uses the AI server microphone)',
                      onPressed: _busy ? null : () => unawaited(_run(widget.service.listen, voice: true)),
                      icon: Icon(_listening ? Icons.graphic_eq : Icons.mic),
                      color: _listening ? Colors.redAccent : null,
                    ),
                  ],
                ),
                if (_busy) ...[
                  const SizedBox(height: 10),
                  const LinearProgressIndicator(minHeight: 2),
                ],
                const SizedBox(height: 8),
                const Text(
                  'Opens screens and filters only. It cannot start processes or move the robot.',
                  style: TextStyle(color: Colors.white38, fontSize: 11),
                ),
              ],
            ),
          ),
        FloatingActionButton(
          tooltip: 'AI Commander',
          onPressed: () => setState(() => _open = !_open),
          child: Icon(_open ? Icons.close : Icons.assistant),
        ),
      ],
    );
  }
}
