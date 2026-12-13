class ResponsiveBreakpoints {
  static const double mobile = 600;
  static const double tablet = 1024;

  static bool isMobile(double width) => width < mobile;

  static bool isTablet(double width) => width >= mobile && width < tablet;

  static bool isDesktop(double width) => width >= tablet;

  static double sidebarWidth(double width) {
    if (isMobile(width)) {
      return (width * 0.84).clamp(260.0, 320.0).toDouble();
    }
    if (isTablet(width)) {
      return 300;
    }
    return 320;
  }

  static double rightPanelWidth(double width) {
    if (width < 420) {
      return (width * 0.9).clamp(250.0, 320.0).toDouble();
    }
    if (isTablet(width)) {
      return 280;
    }
    return 320;
  }

  static double dialogWidth(double width, {double max = 600}) {
    return (width * 0.92).clamp(280.0, max).toDouble();
  }
}

/// The three layouts a page's *content column* can take.
///
/// Measured on the width the page is actually given — after the shell's sidebar
/// has taken its 320px — and not on the window. That distinction is the whole
/// point: a 1583px window leaves ~1263px of content and must read as [medium],
/// while the old window-level 1024px check kept calling it desktop and kept the
/// five-up row and the side-by-side cards that no longer fit.
enum ContentSize { wide, medium, compact }

class ContentBreakpoints {
  const ContentBreakpoints._();

  /// Wide is the width at which the dashboard's design measurements were drawn:
  /// five service tiles at the brief's padding, two panels beside each other,
  /// and four reading cards in one row all have room to breathe.
  static const double wide = 1300;

  /// Below this the five-up service row and the four-up reading row stop
  /// reading as rows (the medium tier keeps both but tighter), and the tasks
  /// and schedule panels must stack. The tests pin 900, 1200, 1583, 1917 and
  /// 2560 so the tiers are exercised end to end.
  static const double medium = 900;

  static ContentSize of(double contentWidth) {
    if (contentWidth >= wide) return ContentSize.wide;
    if (contentWidth >= medium) return ContentSize.medium;
    return ContentSize.compact;
  }

  /// Window width under which the home page hands the sidebar to a drawer
  /// instead of squeezing it beside the content.
  ///
  /// Sidebar (320) plus the medium tier's floor (900): below this, showing both
  /// would leave the content in the compact tier with a 320px sidebar eating a
  /// third of the window. The value is derived so the two numbers cannot drift.
  static const double shellCompactWidth = medium + 320;
}
