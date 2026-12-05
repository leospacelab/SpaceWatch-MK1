import 'dart:async';
import 'package:flutter/material.dart';

/// Widget che mostra del testo e, se la sua lunghezza supera lo spazio orizzontale
/// disponibile, lo fa scorrere avanti e indietro in modo che sia sempre leggibile.
class ScrollingText extends StatefulWidget {
  final String text;
  final TextStyle? style;
  final TextAlign? textAlign;
  final Duration pauseDuration;

  const ScrollingText(
    this.text, {
    super.key,
    this.style,
    this.textAlign,
    this.pauseDuration = const Duration(seconds: 2),
  });

  @override
  State<ScrollingText> createState() => _ScrollingTextState();
}

class _ScrollingTextState extends State<ScrollingText>
    with WidgetsBindingObserver {
  final ScrollController _scrollController = ScrollController();
  bool _isDisposed = false;
  bool _isForeground = true;
  bool _loopRunning = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final life = WidgetsBinding.instance.lifecycleState;
    _isForeground = (life == null || life == AppLifecycleState.resumed);
    WidgetsBinding.instance.addPostFrameCallback((_) => _startAnimation());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = (state == AppLifecycleState.resumed);
    if (active == _isForeground) return;
    _isForeground = active;
    if (_isForeground && !_loopRunning && !_isDisposed && mounted) {
      _startAnimation();
    }
  }

  @override
  void didUpdateWidget(covariant ScrollingText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
    }
  }

  Future<void> _startAnimation() async {
    if (_loopRunning) return;
    _loopRunning = true;
    try {
      while (!_isDisposed && mounted && _isForeground) {
        await Future.delayed(widget.pauseDuration);
        if (_isDisposed || !mounted || !_isForeground || !_scrollController.hasClients) break;

        final maxScroll = _scrollController.position.maxScrollExtent;
        if (maxScroll <= 0) {
          await Future.delayed(const Duration(seconds: 2));
          continue;
        }

        final durationMs = (maxScroll * 45).clamp(1500, 9000).toInt();
        final duration = Duration(milliseconds: durationMs);

        // Scorre fino in fondo
        await _scrollController.animateTo(
          maxScroll,
          duration: duration,
          curve: Curves.linear,
        );

        await Future.delayed(widget.pauseDuration);
        if (_isDisposed || !mounted || !_isForeground || !_scrollController.hasClients) break;

        // Torna all'inizio
        await _scrollController.animateTo(
          0,
          duration: duration,
          curve: Curves.linear,
        );
      }
    } finally {
      _loopRunning = false;
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SingleChildScrollView(
        controller: _scrollController,
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        child: Text(
          widget.text,
          style: widget.style,
          textAlign: widget.textAlign,
        ),
      ),
    );
  }
}
