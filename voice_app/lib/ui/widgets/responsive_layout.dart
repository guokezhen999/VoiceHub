import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Layout measurements and responsive breakpoints derived from available box constraints.
@immutable
class ResponsiveMetrics {
  const ResponsiveMetrics({
    required this.width,
    required this.height,
  });

  factory ResponsiveMetrics.fromConstraints(BoxConstraints constraints) {
    final w = constraints.maxWidth.isFinite ? constraints.maxWidth : 0.0;
    final h = constraints.maxHeight.isFinite ? constraints.maxHeight : 0.0;
    return ResponsiveMetrics(width: w, height: h);
  }

  final double width;
  final double height;

  double get aspectRatio => height > 0 ? width / height : 1.0;

  bool get isLandscape => width > height;

  /// Two-column split is active when landscape and wide enough to avoid cramped columns.
  bool get isTwoColumn => width > height && width >= 680;

  /// True on wide desktop viewports where side-by-side panels have generous room.
  bool get isUltraWide => width >= 1120 && aspectRatio >= 1.45;

  /// Dynamic column count for the home screen grid based on aspect ratio and width.
  int get homeColumns {
    if (width < 460 || aspectRatio < 0.72) {
      return 1;
    }
    if (aspectRatio < 1.15 || width < 760) {
      return 2;
    }
    if (aspectRatio >= 1.85 && width >= 1160) {
      return 4;
    }
    return 3;
  }

  /// Outer padding for screen bodies.
  double get pagePadding => isTwoColumn ? 20.0 : 16.0;

  /// Gap between adjacent columns in two-column layouts.
  double get columnGap => width >= 1080 ? 20.0 : 16.0;

  /// Adaptive sidebar width for two-column feature screens.
  double sidebarWidth({
    double ratio = 0.37,
    double min = 280.0,
    double max = 420.0,
  }) {
    final usable = math.max(0.0, width - pagePadding * 2 - columnGap);
    final upper = math.min(max, math.max(min, usable * 0.46));
    return (usable * ratio).clamp(min, upper);
  }

  /// Maximum comfortable width for single-column portrait layouts on large screens.
  double get singleColumnMaxWidth => 780.0;
}

/// Shared responsive shell for feature screens.
///
/// When [ResponsiveMetrics.isTwoColumn] is true (`width > height && width >= 680`),
/// renders [leftColumnBuilder] (independently scrollable sidebar) alongside
/// [rightColumnBuilder] (full-height primary workspace). Otherwise renders
/// [singleColumnBuilder].
class ResponsiveTwoColumnLayout extends StatelessWidget {
  const ResponsiveTwoColumnLayout({
    super.key,
    required this.leftColumnBuilder,
    required this.rightColumnBuilder,
    required this.singleColumnBuilder,
    this.sidebarRatio = 0.37,
    this.sidebarMinWidth = 280.0,
    this.sidebarMaxWidth = 420.0,
    this.maxTwoColumnWidth = 1600.0,
    this.leftScrollController,
  });

  final Widget Function(BuildContext context, ResponsiveMetrics metrics)
      leftColumnBuilder;
  final Widget Function(BuildContext context, ResponsiveMetrics metrics)
      rightColumnBuilder;
  final Widget Function(BuildContext context, ResponsiveMetrics metrics)
      singleColumnBuilder;
  final double sidebarRatio;
  final double sidebarMinWidth;
  final double sidebarMaxWidth;
  final double maxTwoColumnWidth;
  final ScrollController? leftScrollController;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final metrics = ResponsiveMetrics.fromConstraints(constraints);
        if (!metrics.isTwoColumn) {
          return singleColumnBuilder(context, metrics);
        }

        final effectiveWidth = math.min(metrics.width, maxTwoColumnWidth);
        final effectiveMetrics = ResponsiveMetrics(
          width: effectiveWidth,
          height: metrics.height,
        );
        final sidebarW = effectiveMetrics.sidebarWidth(
          ratio: sidebarRatio,
          min: sidebarMinWidth,
          max: sidebarMaxWidth,
        );
        final pad = effectiveMetrics.pagePadding;
        final gap = effectiveMetrics.columnGap;

        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxTwoColumnWidth),
            child: Padding(
              padding: EdgeInsets.all(pad),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: sidebarW,
                    child: SingleChildScrollView(
                      controller: leftScrollController,
                      physics: const BouncingScrollPhysics(),
                      child: leftColumnBuilder(context, effectiveMetrics),
                    ),
                  ),
                  SizedBox(width: gap),
                  Expanded(
                    child: rightColumnBuilder(context, effectiveMetrics),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Centers content within [maxWidth] so wide portrait/square layouts stay readable.
class CenteredSingleColumn extends StatelessWidget {
  const CenteredSingleColumn({
    super.key,
    required this.child,
    this.maxWidth = 780.0,
  });

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    );
  }
}
