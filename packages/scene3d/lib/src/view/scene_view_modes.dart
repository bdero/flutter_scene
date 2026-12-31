// Imports nothing, so a program that only names these (a server that
// pre-renders a view) does not compile the engine.

/// Controls how a view schedules frames.
/// {@category Widgets}
enum SceneRenderMode {
  /// Ticks and renders every display frame while the view ticks itself.
  /// The default.
  continuous,

  /// Renders only while settling after reveal, a change to the view, pointer
  /// interaction, a scene repaint signal, or an explicit frame request, then
  /// stops until the next change so an idle view spends no CPU or GPU time.
  onDemand,
}

/// Whether a view reports the platform's reduced-motion preference.
/// {@category Widgets}
enum ReducedMotionPolicy {
  /// Reports the platform's preference. The default.
  respectPlatform,

  /// Always reports no preference.
  ignore,
}
