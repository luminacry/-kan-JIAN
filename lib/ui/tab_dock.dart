import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../ios/ios_theme.dart';
import 'icons.dart';
import 'motion.dart';
import 'tokens.dart';

class ReaderTabDock extends StatefulWidget {
  const ReaderTabDock({
    super.key,
    required this.selectedIndex,
    required this.pagePosition,
    required this.pageDragging,
    required this.onSelected,
    required this.onSearch,
    required this.searchKey,
    this.hasUpdate = false,
  });

  final int selectedIndex;
  final ValueListenable<double> pagePosition;
  final ValueListenable<bool> pageDragging;
  final ValueChanged<int> onSelected;
  final VoidCallback onSearch;
  final GlobalKey searchKey;
  final bool hasUpdate;

  @override
  State<ReaderTabDock> createState() => _ReaderTabDockState();
}

class _ReaderTabDockState extends State<ReaderTabDock> with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const _items = [('book', 'bookFill', '书架'), ('compass', 'compassFill', '发现'), ('person', 'personFill', '我的')];
  static final _lightGlass = LiquidGlassSettings.ios27Light.copyWith(
    shadow: const [BoxShadow(color: Color(0x18141A25), blurRadius: 14, offset: Offset(0, 5))],
  );
  static final _darkGlass = LiquidGlassSettings.ios27Dark.copyWith(glassColor: const Color(0x12FFFFFF), bodyShade: .52);
  final _focusNodes = List.generate(4, (_) => FocusNode());
  late final _motion = _DockMotion(this, widget.selectedIndex.toDouble());
  int? _pointer;
  int? _focusIndex;
  double _pitch = 1;
  double _pointerPosition = 0;
  Offset _pointerStart = Offset.zero;
  bool _reduced = false;
  bool _enabled = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.pagePosition.addListener(_followPage);
    widget.pageDragging.addListener(_followPage);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = Motion.reduced(context);
    _enabled = TickerMode.valuesOf(context).enabled;
    _motion.reduced = _reduced;
    if (_reduced || !_enabled) {
      _pointer = null;
      _motion.reset(widget.selectedIndex.toDouble());
    }
  }

  @override
  void didUpdateWidget(ReaderTabDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pagePosition != widget.pagePosition || oldWidget.pageDragging != widget.pageDragging) {
      oldWidget.pagePosition.removeListener(_followPage);
      oldWidget.pageDragging.removeListener(_followPage);
      widget.pagePosition.addListener(_followPage);
      widget.pageDragging.addListener(_followPage);
    }
    if (oldWidget.selectedIndex != widget.selectedIndex && !widget.pageDragging.value) {
      _pointer = null;
      if (_motion.lens.target != widget.selectedIndex) {
        _motion.press(widget.selectedIndex.toDouble());
        _motion.release(widget.selectedIndex);
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _pointer = null;
      _motion.reset(widget.selectedIndex.toDouble());
    }
  }

  void _followPage() {
    if (_pointer != null || !_enabled) return;
    if (widget.pageDragging.value) {
      _motion.follow(widget.pagePosition.value.clamp(0, 2));
    } else if (_motion.following) {
      _motion.settle(widget.pagePosition.value.round().clamp(0, 2).toDouble());
    }
  }

  double _positionAt(double localX) {
    final raw = (localX - 5) / _pitch - .5;
    final bound = raw.clamp(0.0, 2.0);
    final over = raw - bound;
    return bound + over.sign * .16 * (1 - 1 / (over.abs() * 3 + 1));
  }

  void _pointerDown(PointerDownEvent event) {
    if (_pointer != null || event.buttons != kPrimaryButton) return;
    _pointer = event.pointer;
    _pointerStart = event.localPosition;
    _pointerPosition = _positionAt(event.localPosition.dx).round().clamp(0, 2).toDouble();
    _motion.press(_pointerPosition);
  }

  void _pointerMove(PointerMoveEvent event) {
    if (_pointer != event.pointer) return;
    if (event.localPosition.dy < -48 || event.localPosition.dy > Dock.height + 48) {
      _cancelPointer();
      return;
    }
    if ((event.localPosition.dx - _pointerStart.dx).abs() < 5 && !_motion.dragging) return;
    _pointerPosition = _positionAt(event.localPosition.dx);
    _motion.drag(_pointerPosition);
  }

  void _cancelPointer() {
    if (_pointer == null) return;
    _pointer = null;
    _motion.release(widget.selectedIndex);
  }

  void _commit(int index) {
    if (index != widget.selectedIndex) HapticFeedback.selectionClick();
    widget.onSelected(index);
  }

  void _activate(int index) {
    _pointer = null;
    _motion.press(index.toDouble());
    _motion.release(index);
    _commit(index);
  }

  void _moveFocus(int index) {
    _activate(index);
    _focusNodes[index].requestFocus();
  }

  void _activateSearch() {
    _motion.pressSearch();
    _motion.releaseSearch();
    widget.onSearch();
  }

  Widget _action({required int index, required String label, required VoidCallback activate, required Widget child}) => FocusableActionDetector(
    focusNode: _focusNodes[index],
    mouseCursor: SystemMouseCursors.click,
    onShowFocusHighlight: (visible) => setState(() => _focusIndex = visible ? index : (_focusIndex == index ? null : _focusIndex)),
    shortcuts: const {SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(), SingleActivator(LogicalKeyboardKey.space): ActivateIntent()},
    actions: {
      ActivateIntent: CallbackAction<ActivateIntent>(
        onInvoke: (_) {
          activate();
          return null;
        },
      ),
    },
    child: Semantics(
      label: label,
      button: true,
      selected: index < 3 ? index == widget.selectedIndex : null,
      excludeSemantics: true,
      onTap: activate,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(27),
          border: _focusIndex == index ? Border.all(color: IosColors.ink, width: 2) : null,
        ),
        child: child,
      ),
    ),
  );

  Widget _item(int index) {
    final item = _items[index];
    final selected = index == widget.selectedIndex;
    final badge = index == 0 && widget.hasUpdate && !selected;
    final outline = AppIcon(item.$1, size: 23, color: IosColors.tab, stroke: 1.7);
    final filled = AppIcon(item.$2, size: 23, color: IosColors.dockAccent, stroke: 1.7);
    return Expanded(
      child: _action(
        index: index,
        label: badge ? '${item.$3}，有更新' : item.$3,
        activate: () => _activate(index),
        child: AnimatedBuilder(
          animation: _motion,
          builder: (context, _) {
            final weight = ((.67 - (_motion.lens.value - index).abs()) / .36).clamp(0.0, 1.0);
            final lift = _reduced ? 0.0 : _motion.lift.value.clamp(0.0, 1.15);
            return Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Transform.translate(
                  offset: Offset(0, -lift * weight * .6),
                  child: Transform.scale(
                    scale: 1 + .1 * lift * weight,
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Opacity(opacity: 1 - weight, child: outline),
                        Opacity(opacity: weight, child: filled),
                        if (badge)
                          Positioned(
                            top: -1,
                            right: -3,
                            child: Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                color: IosColors.ink,
                                shape: BoxShape.circle,
                                border: Border.all(color: IosColors.surface, width: 1.5),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  item.$3,
                  style: TextStyle(
                    fontSize: 11,
                    height: 14 / 11,
                    color: weight > .48 ? IosColors.dockAccent : IosColors.tab,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _surface(bool refract, Widget child) {
    if (!refract) return Glass(radius: 32, child: child);
    return AdaptiveGlass(
      quality: GlassQuality.premium,
      shape: const LiquidRoundedRectangle(borderRadius: 32),
      settings: IosColors.isDark ? _darkGlass : _lightGlass,
      child: child,
    );
  }

  Widget _refraction(double lift) => Stack(
    clipBehavior: Clip.none,
    children: [
      AnimatedGlassIndicator(
        velocity: 0,
        itemCount: 1,
        alignment: Alignment.center,
        expansion: EdgeInsets.zero,
        thickness: lift,
        quality: GlassQuality.premium,
        indicatorColor: Colors.transparent,
        isBackgroundIndicator: false,
        paintBackground: false,
        pinchStrength: .6,
        settings: const LiquidGlassSettings(
          thickness: 16,
          refractiveIndex: 1.09,
          lightIntensity: 1.25,
          edgeAbsorption: .08,
          shadow: [BoxShadow(color: Color(0x30000000), blurRadius: 9, offset: Offset(0, 3))],
        ),
      ),
    ],
  );

  Widget _lens({required bool refract, bool foreground = false}) => Positioned(
    left: 5,
    top: 5,
    bottom: 5,
    width: _pitch,
    child: IgnorePointer(
      child: AnimatedBuilder(
        animation: _motion,
        builder: (context, _) {
          final lift = _motion.lift.value.clamp(0.0, 1.0);
          if (foreground && lift <= .05) return const SizedBox.shrink();
          final shape = _motion.jelly.value.clamp(-.075, .12);
          final tint = IosColors.isDark ? const Color(0x1FFFFFFF) : const Color(0x14161923);
          return Transform.translate(
            offset: Offset(_motion.lens.value * _pitch + _motion.edge.value, 0),
            child: Transform.scale(
              scaleX: (1 + .14 * lift) * (1 + shape),
              scaleY: (1 + .23 * lift) * (1 - shape * .8),
              child: foreground
                  ? _refraction(lift)
                  : DecoratedBox(
                      key: const ValueKey('tab-dock-lens'),
                      decoration: ShapeDecoration(
                        color: refract ? tint.withValues(alpha: tint.a * (1 - lift)) : tint,
                        shape: const StadiumBorder(),
                      ),
                    ),
            ),
          );
        },
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final refract = ImageFilter.isShaderFilterSupported && !GlassScope.reduced(context);
    return GlassBackdropGroup(enabled: refract, child: _dock(refract));
  }

  Widget _dock(bool refract) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 18),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _moveFocus((widget.selectedIndex + 2) % 3),
              const SingleActivator(LogicalKeyboardKey.arrowRight): () => _moveFocus((widget.selectedIndex + 1) % 3),
              const SingleActivator(LogicalKeyboardKey.home): () => _moveFocus(0),
              const SingleActivator(LogicalKeyboardKey.end): () => _moveFocus(2),
              const SingleActivator(LogicalKeyboardKey.escape): _cancelPointer,
            },
            child: LayoutBuilder(
              builder: (context, constraints) {
                _pitch = (constraints.maxWidth - 10) / 3;
                return Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: _pointerDown,
                  onPointerMove: _pointerMove,
                  onPointerCancel: (event) {
                    if (event.pointer == _pointer) _cancelPointer();
                  },
                  onPointerUp: (event) {
                    if (_pointer != event.pointer) return;
                    _pointer = null;
                    final index = _pointerPosition.round().clamp(0, 2);
                    _motion.release(index);
                    _commit(index);
                  },
                  child: Stack(
                    clipBehavior: Clip.none,
                    fit: StackFit.expand,
                    children: [
                      AnimatedBuilder(
                        animation: _motion,
                        child: IgnorePointer(child: _surface(refract, const SizedBox.expand())),
                        builder: (context, child) => Transform.translate(
                          offset: Offset(_motion.edge.value, 0),
                          child: Transform.scale(scaleX: 1 + .018 * _motion.swell.value, scaleY: 1 + .025 * _motion.swell.value, child: child),
                        ),
                      ),
                      _lens(refract: refract),
                      Padding(
                        padding: const EdgeInsets.all(5),
                        child: Row(children: [for (var index = 0; index < 3; index++) _item(index)]),
                      ),
                      if (refract && !_reduced) _lens(refract: refract, foreground: true),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
        const SizedBox(width: 12),
        SizedBox.square(
          dimension: Dock.height,
          child: _action(
            index: 3,
            label: '搜索',
            activate: _activateSearch,
            child: Listener(
              onPointerDown: (event) {
                if (event.buttons == kPrimaryButton) _motion.pressSearch();
              },
              onPointerUp: (_) => _motion.releaseSearch(),
              onPointerCancel: (_) => _motion.releaseSearch(),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onTap: widget.onSearch,
                onTapCancel: _motion.releaseSearch,
                child: AnimatedBuilder(
                  animation: _motion,
                  child: _surface(
                    refract,
                    Center(child: AppIcon('search', key: widget.searchKey, size: 25, color: IosColors.ink, stroke: 1.8)),
                  ),
                  builder: (context, child) => Transform.scale(scale: 1 + .065 * _motion.search.value, child: child),
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.pagePosition.removeListener(_followPage);
    widget.pageDragging.removeListener(_followPage);
    for (final node in _focusNodes) {
      node.dispose();
    }
    _motion.dispose();
    super.dispose();
  }
}

class _DockMotion extends ChangeNotifier {
  _DockMotion(TickerProvider vsync, double position) {
    lens.snap(position);
    _ticker = vsync.createTicker(_tick);
  }

  final lens = _DockSpring();
  final lift = _DockSpring();
  final swell = _DockSpring();
  final jelly = _DockSpring();
  final edge = _DockSpring();
  final search = _DockSpring();
  late final _springs = [lens, lift, swell, jelly, edge, search];
  late final Ticker _ticker;
  Duration _last = Duration.zero;
  bool reduced = false;
  bool dragging = false;
  bool following = false;
  bool _releasePending = false;
  bool _searchRelease = false;

  void press(double position) {
    following = false;
    dragging = false;
    _releasePending = false;
    lens.target = position;
    lift.target = reduced ? 0 : 1;
    swell.target = reduced ? 0 : 1;
    _wake();
  }

  void drag(double position) {
    dragging = true;
    lens.target = position;
    edge.target = reduced ? 0 : (position - position.clamp(0, 2)) * 19;
    _wake();
  }

  void release(int index) {
    dragging = false;
    lens.target = index.toDouble();
    swell.target = edge.target = 0;
    _releasePending = !reduced && lift.target > 0;
    _wake();
  }

  void follow(double position) {
    following = true;
    _releasePending = false;
    lens.target = position;
    lift.target = reduced ? 0 : .45;
    _wake();
  }

  void settle(double position) {
    following = false;
    _releasePending = false;
    lens.target = position;
    lift.target = swell.target = edge.target = 0;
    _wake();
  }

  void pressSearch() {
    search.target = reduced ? 0 : 1;
    _searchRelease = false;
    _wake();
  }

  void releaseSearch() {
    _searchRelease = !reduced && search.target > 0;
    _wake();
  }

  void reset(double position) {
    _ticker.stop();
    _releasePending = _searchRelease = dragging = following = false;
    for (final spring in _springs) {
      spring.snap(0);
    }
    lens.snap(position);
    notifyListeners();
  }

  void _wake() {
    if (reduced) {
      for (final spring in _springs) {
        spring.snap(spring.target);
      }
      notifyListeners();
    } else if (!_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    }
  }

  static double _soft(double value) => 2 / (1 + math.exp(-2 * value)) - 1;

  void _tick(Duration elapsed) {
    final delta = ((elapsed - _last).inMicroseconds / Duration.microsecondsPerSecond).clamp(0.0, .032);
    _last = elapsed;
    // 克制弹性 ζ=0.82（stiffness 340, damping 30.2），跟手且落位轻弹不晃眼。
    lens.advance(dragging || following ? 1024 : 340, dragging || following ? 57.6 : 30.2, delta);
    lift.advance(520, 38, delta);
    swell.advance(340, 30.2, delta);
    edge.advance(760, 46, delta);
    search.advance(360, 31, delta);
    final acceleration = 340 * (lens.target - lens.value) - 30.2 * lens.velocity;
    final braking = math.max(0.0, -acceleration * lens.velocity.sign);
    jelly.target = .11 * _soft(lens.velocity.abs() / 3) - .07 * _soft(braking / 35);
    jelly.advance(230, 23, delta);
    if (_releasePending && lift.value > .94 && (lens.target - lens.value).abs() < .045) {
      lift.target = 0;
      _releasePending = false;
    }
    if (_searchRelease && search.value > .94) {
      search.target = 0;
      _searchRelease = false;
    }
    if (!_releasePending && !_searchRelease && _springs.every((spring) => spring.settled)) {
      jelly.target = 0;
      for (final spring in _springs) {
        spring.snap(spring.target);
      }
      _ticker.stop();
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }
}

class _DockSpring {
  double value = 0;
  double velocity = 0;
  double target = 0;

  bool get settled => (target - value).abs() < .0008 && velocity.abs() < .008;

  void snap(double position) {
    value = target = position;
    velocity = 0;
  }

  void advance(double stiffness, double damping, double delta) {
    final steps = math.max(1, (delta / .008).ceil());
    final step = delta / steps;
    for (var index = 0; index < steps; index++) {
      velocity += (stiffness * (target - value) - damping * velocity) * step;
      value += velocity * step;
    }
  }
}
