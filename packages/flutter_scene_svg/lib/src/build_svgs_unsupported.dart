/// Build hooks run on the host, never on the web.
///
/// {@category SVG}
void buildSvgs(
  Object input,
  Object output, {
  String discoveryRoot = 'assets/',
}) => throw UnsupportedError('Build hooks do not run on the web.');
