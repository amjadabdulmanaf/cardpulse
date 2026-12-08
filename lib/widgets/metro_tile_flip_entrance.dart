import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Windows 8 Metro 3D Y-Axis Flip Entrance Animation
class MetroTileFlipEntrance extends StatefulWidget {
  final Widget child;
  final int delayMs;
  final Duration duration;

  const MetroTileFlipEntrance({
    super.key,
    required this.child,
    this.delayMs = 0,
    this.duration = const Duration(milliseconds: 650),
  });

  @override
  State<MetroTileFlipEntrance> createState() => _MetroTileFlipEntranceState();
}

class _MetroTileFlipEntranceState extends State<MetroTileFlipEntrance>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _flipAnimation;
  late Animation<double> _opacityAnimation;
  Timer? _delayTimer;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: widget.duration,
    );

    // Flips on Y-axis from -90 deg (-pi/2) to 0 deg
    _flipAnimation = Tween<double>(begin: -math.pi / 2, end: 0.0).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeOutBack),
    );

    _opacityAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _controller, curve: const Interval(0.0, 0.4, curve: Curves.easeIn)),
    );

    // Ensure animation starts after the first frame is painted on screen
    _delayTimer = Timer(Duration(milliseconds: widget.delayMs + 60), () {
      if (mounted) {
        _controller.forward();
      }
    });
  }

  @override
  void dispose() {
    _delayTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // FadeTransition updates an opacity layer directly (no rebuild, no Opacity saveLayer),
    // and the child subtree is passed through AnimatedBuilder so it is never rebuilt per frame.
    return FadeTransition(
      opacity: _opacityAnimation,
      child: AnimatedBuilder(
        animation: _controller,
        child: widget.child,
        builder: (context, child) {
          // Keep the same widget type at all times so the child's state is never recreated;
          // once the entrance is done the matrix is a plain identity.
          final transform = _controller.isCompleted
              ? Matrix4.identity()
              : (Matrix4.identity()
                ..setEntry(3, 2, 0.002) // Perspective depth
                ..rotateY(_flipAnimation.value));
          return Transform(
            alignment: Alignment.center,
            transform: transform,
            child: child,
          );
        },
      ),
    );
  }
}
