import 'package:flutter/gestures.dart' show DeviceGestureSettings;
import 'package:flutter/material.dart';

/// 单页：双击放大/还原，捏合缩放；未放大时不拦截左右翻页。
class ZoomablePage extends StatefulWidget {
  const ZoomablePage({super.key, required this.child});

  final Widget child;

  @override
  State<ZoomablePage> createState() => _ZoomablePageState();
}

class _ZoomablePageState extends State<ZoomablePage> with SingleTickerProviderStateMixin {
  final _t = TransformationController();
  late final _anim = AnimationController(vsync: this, duration: const Duration(milliseconds: 220));
  Animation<Matrix4>? _tween;
  Offset _doubleTapAt = Offset.zero;
  bool _zoomed = false;
  final _pointers = <int>{};

  void _onPointer(PointerEvent event) {
    final multiple = _pointers.length > 1;
    if (event is PointerDownEvent) {
      _pointers.add(event.pointer);
    } else {
      _pointers.remove(event.pointer);
    }
    if (multiple != (_pointers.length > 1)) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _anim.addListener(() => _t.value = _tween!.value);
    _t.addListener(() {
      final z = _t.value.getMaxScaleOnAxis() > 1.01;
      if (z != _zoomed) setState(() => _zoomed = z);
    });
  }

  @override
  void dispose() {
    _anim.dispose();
    _t.dispose();
    super.dispose();
  }

  void _toggleZoom() {
    final Matrix4 end;
    if (_zoomed) {
      end = Matrix4.identity();
    } else {
      const s = 2.5;
      final p = _doubleTapAt;
      end = Matrix4.identity()
        ..translateByDouble(-p.dx * (s - 1), -p.dy * (s - 1), 0, 1)
        ..scaleByDouble(s, s, 1, 1);
    }
    _tween = Matrix4Tween(begin: _t.value, end: end).animate(CurvedAnimation(parent: _anim, curve: Curves.easeOutCubic));
    _anim.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
        onDoubleTapDown: (d) => _doubleTapAt = d.localPosition,
        onDoubleTap: _toggleZoom,
        child: Listener(
          onPointerDown: _onPointer,
          onPointerUp: _onPointer,
          onPointerCancel: _onPointer,
          child: MediaQuery(
            // panEnabled 只控制平移效果，缩放识别器仍会抢走快速单指滑动。
            data: MediaQuery.of(context).copyWith(
              gestureSettings: DeviceGestureSettings(touchSlop: _zoomed || _pointers.length > 1 ? 1 : double.infinity),
            ),
            child: InteractiveViewer(
              transformationController: _t,
              minScale: 1,
              maxScale: 4,
              panEnabled: _zoomed,
              child: SizedBox.expand(child: widget.child),
            ),
          ),
        ),
      );
}
