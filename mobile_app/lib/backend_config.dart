class BackendConfig {
  static const String baseUrl = String.fromEnvironment(
    'BACKEND_BASE_URL',
    defaultValue: '',
  );

  static bool get isConfigured => baseUrl.trim().isNotEmpty;

  static Uri endpoint(String path) => endpointFor(baseUrl, path);

  static Uri endpointFor(String baseUrl, String path) {
    final normalizedBaseUrl = baseUrl.trim();
    final parsedBaseUrl = Uri.tryParse(normalizedBaseUrl);
    if (normalizedBaseUrl.isEmpty ||
        parsedBaseUrl == null ||
        !parsedBaseUrl.hasAuthority ||
        !const {'http', 'https'}.contains(parsedBaseUrl.scheme) ||
        parsedBaseUrl.query.isNotEmpty ||
        parsedBaseUrl.fragment.isNotEmpty) {
      throw const FormatException(
        'BACKEND_BASE_URL must be an absolute HTTP or HTTPS URL.',
      );
    }

    final normalizedPath = path.replaceFirst(RegExp(r'^/+'), '');
    if (normalizedPath.isEmpty) {
      throw const FormatException('Backend endpoint path cannot be empty.');
    }

    final base = normalizedBaseUrl.replaceFirst(RegExp(r'/+$'), '');
    return Uri.parse('$base/$normalizedPath');
  }
}
