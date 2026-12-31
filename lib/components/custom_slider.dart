import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:venera/foundation/app.dart';

/// patched slider.dart with RtL support
class _SliderDefaultsM3 extends SliderThemeData {
  _SliderDefaultsM3(this.context) : super(trackHeight: 4.0);

  final BuildContext context;
  late final ColorScheme _colors = Theme.of(context).colorScheme;

  @override
  Color? get activeTrackColor => _colors.primary;

  @override
  Color? get inactiveTrackColor => _colors.surfaceContainerHighest;

  @override
  Color? get secondaryActiveTrackColor => _colors.primary.toOpacity(0.54);

  @override
  Color? get disabledActiveTrackColor => _colors.onSurface.toOpacity(0.38);

  @override
  Color? get disabledInactiveTrackColor => _colors.onSurface.toOpacity(0.12);

  @override
  Color? get disabledSecondaryActiveTrackColor =>
      _colors.onSurface.toOpacity(0.12);

  @override
  Color? get activeTickMarkColor => _colors.onPrimary.toOpacity(0.38);

  @override
  Color? get inactiveTickMarkColor => _colors.onSurfaceVariant.toOpacity(0.38);

  @override
  Color? get disabledActiveTickMarkColor => _colors.onSurface.toOpacity(0.38);

  @override
  Color? get disabledInactiveTickMarkColor => _colors.onSurface.toOpacity(0.38);

  @override
  Color? get thumbColor => _colors.primary;

  @override
  Color? get disabledThumbColor =>
      Color.alphaBlend(_colors.onSurface.toOpacity(0.38), _colors.surface);

  @override
  Color? get overlayColor =>
      WidgetStateColor.resolveWith((Set<WidgetState> states) {
        if (states.contains(WidgetState.dragged)) {
          return _colors.primary.toOpacity(0.1);
        }
        if (states.contains(WidgetState.hovered)) {
          return _colors.primary.toOpacity(0.08);
        }
        if (states.contains(WidgetState.focused)) {
          return _colors.primary.toOpacity(0.1);
        }

        return Colors.transparent;
      });

  @override
  TextStyle? get valueIndicatorTextStyle =>
      Theme.of(context).textTheme.labelMedium!
          .copyWith(color: _colors.onPrimary);

  @override
  SliderComponentShape? get valueIndicatorShape =>
      const DropSliderValueIndicatorShape();
}

class CustomSlider extends StatefulWidget {
  const CustomSlider({
    required this.min,
    required this.max,
    required this.value,
    required this.divisions,
    required this.onChanged,
    required this.focusNode,
    this.reversed = false,
    super.key,
  });

  final double min;

  final double max;

  final double value;

  final int divisions;

  final void Function(double) onChanged;

  final FocusNode? focusNode;

  final bool reversed;

  @override
  State<CustomSlider> createState() => _CustomSliderState();
}

class _CustomSliderState extends State<CustomSlider> {
  late double value;

  @override
  void initState() {
    super.initState();
    value = widget.value;
  }

  @override
  void didUpdateWidget(CustomSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value) {
      setState(() {
        value = widget.value;
      });
    }
  }

  double get _step {
    final range = widget.max - widget.min;
    if (range <= 0) return 0;
    if (widget.divisions > 0) return range / widget.divisions;
    return range / 20;
  }

  void _nudge(double direction) {
    final step = _step;
    if (step <= 0) return;
    final delta = widget.reversed ? -direction : direction;
    final next = (value + delta * step).clamp(widget.min, widget.max);
    widget.onChanged.call(next);
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
        event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _nudge(-1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight ||
        event.logicalKey == LogicalKeyboardKey.arrowUp) {
      _nudge(1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final theme = _SliderDefaultsM3(context);
    final range = widget.max - widget.min;
    final ratio = range > 0
        ? ((value - widget.min) / range).clamp(0.0, 1.0)
        : 0.0;
    final interactive = range > 0 && widget.divisions > 0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final slider = MouseRegion(
            cursor: interactive ? SystemMouseCursors.click : MouseCursor.defer,
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTapDown: interactive
                  ? (details) {
                      var dx = details.localPosition.dx.clamp(
                        0.0,
                        constraints.maxWidth,
                      );
                      if (widget.reversed) {
                        dx = constraints.maxWidth - dx;
                      }
                      var gap = constraints.maxWidth / widget.divisions;
                      var gapValue = range / widget.divisions;
                      if (gap <= 0) return;
                      final next = ((dx / gap).round() * gapValue + widget.min)
                          .clamp(widget.min, widget.max);
                      widget.onChanged.call(next);
                    }
                  : null,
              onHorizontalDragUpdate: interactive
                  ? (details) {
                      var dx = details.localPosition.dx.clamp(
                        0.0,
                        constraints.maxWidth,
                      );
                      if (widget.reversed) {
                        dx = constraints.maxWidth - dx;
                      }
                      var gap = constraints.maxWidth / widget.divisions;
                      var gapValue = range / widget.divisions;
                      if (gap <= 0) return;
                      final next = ((dx / gap).round() * gapValue + widget.min)
                          .clamp(widget.min, widget.max);
                      widget.onChanged.call(next);
                    }
                  : null,
              child: SizedBox(
                height: 24,
                child: Center(
                  child: SizedBox(
                    height: 24,
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Positioned.fill(
                          child: Center(
                            child: Container(
                              width: double.infinity,
                              height: 6,
                              decoration: BoxDecoration(
                                color: theme.inactiveTrackColor,
                                borderRadius: const BorderRadius.all(
                                  Radius.circular(10),
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (interactive &&
                            constraints.maxWidth / widget.divisions > 10)
                          Positioned.fill(
                            child: Row(
                              children: () {
                                var res = <Widget>[];
                                for (int i = 0; i < widget.divisions - 1; i++) {
                                  res.add(const Spacer());
                                  res.add(
                                    Container(
                                      width: 4,
                                      height: 4,
                                      decoration: BoxDecoration(
                                        color: theme.inactiveTickMarkColor,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                  );
                                }
                                res.add(const Spacer());
                                return res;
                              }.call(),
                            ),
                          ),
                        Positioned(
                          top: 0,
                          bottom: 0,
                          left: widget.reversed ? null : 0,
                          right: widget.reversed ? 0 : null,
                          child: Center(
                            child: Container(
                              width: constraints.maxWidth * ratio,
                              height: 8,
                              decoration: BoxDecoration(
                                color: theme.activeTrackColor,
                                borderRadius: const BorderRadius.all(
                                  Radius.circular(10),
                                ),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          top: 0,
                          bottom: 0,
                          left: widget.reversed
                              ? null
                              : constraints.maxWidth * ratio - 11,
                          right: !widget.reversed
                              ? null
                              : constraints.maxWidth * ratio - 11,
                          child: Center(
                            child: Container(
                              width: 22,
                              height: 22,
                              decoration: BoxDecoration(
                                color: theme.activeTrackColor,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          return Focus(
            focusNode: widget.focusNode,
            onKeyEvent: _onKeyEvent,
            child: Semantics(
              slider: true,
              enabled: interactive,
              value: value.toStringAsFixed(widget.divisions > 0 ? 0 : 2),
              increasedValue: (value + _step)
                  .clamp(widget.min, widget.max)
                  .toStringAsFixed(widget.divisions > 0 ? 0 : 2),
              decreasedValue: (value - _step)
                  .clamp(widget.min, widget.max)
                  .toStringAsFixed(widget.divisions > 0 ? 0 : 2),
              onIncrease: interactive ? () => _nudge(1) : null,
              onDecrease: interactive ? () => _nudge(-1) : null,
              child: slider,
            ),
          );
        },
      ),
    );
  }
}
