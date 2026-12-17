import 'dart:convert';

class AnalysisRejectedException implements Exception {
  const AnalysisRejectedException(this.message);

  final String message;

  @override
  String toString() => message;
}

class AnalysisApiResponse {
  static Map<String, dynamic> parseSuccessful(String body) {
    late final dynamic decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      throw const FormatException('Invalid response received from AI backend.');
    }

    if (decoded is! Map) {
      throw const FormatException('Invalid response received from AI backend.');
    }

    final response = Map<String, dynamic>.from(decoded);
    if (response['status'] == 'rejected') {
      final validation = response['validation'];
      final validationMessage = validation is Map
          ? validation['message']
          : null;
      final message = response['message'] ?? validationMessage;
      throw AnalysisRejectedException(
        message is String && message.isNotEmpty
            ? message
            : 'This video did not pass cricket batting validation.',
      );
    }

    if (response['status'] != 'success') {
      throw const FormatException('Backend could not complete the analysis.');
    }

    return response;
  }
}
