Map<String, dynamic> buildAnalysisSaveData({
  required int stance,
  required int stroke,
  required int posture,
  required int score,
  required String notes,
  required Object analyzedAt,
  required Map<String, dynamic>? aiAnalysis,
}) {
  final data = <String, dynamic>{
    'status': 'analyzed',
    'analysis': {
      'stance': stance,
      'stroke': stroke,
      'posture': posture,
      'score': score,
      'notes': notes,
      'analyzedAt': analyzedAt,
    },
  };
  if (aiAnalysis != null) data['aiAnalysis'] = aiAnalysis;
  return data;
}

Map<String, dynamic>? analysisInitialFromFirestore(Map<String, dynamic> video) {
  final manualAnalysis = _asStringMap(video['analysis']);
  final aiAnalysis = _asStringMap(video['aiAnalysis']);
  if (manualAnalysis == null && aiAnalysis == null) return null;

  final initial = <String, dynamic>{...?manualAnalysis};
  if (aiAnalysis != null) initial['aiAnalysis'] = aiAnalysis;
  return initial;
}

Map<String, dynamic>? _asStringMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return Map<String, dynamic>.from(value);
  return null;
}
