import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/analysis_api_response.dart';
import 'package:mobile_app/analysis_firestore_data.dart';
import 'package:mobile_app/backend_config.dart';

void main() {
  group('BackendConfig', () {
    test('resolves endpoint using the build-time backend URL', () {
      final base = BackendConfig.baseUrl.replaceFirst(RegExp(r'/+$'), '');
      expect(
        BackendConfig.endpoint('validate-video').toString(),
        '$base/validate-video',
      );
    });

    test('supports LAN and hosted HTTPS base URLs', () {
      expect(
        BackendConfig.endpointFor(
          'http://192.168.1.25:8000/',
          '/validate-video',
        ),
        Uri.parse('http://192.168.1.25:8000/validate-video'),
      );
      expect(
        BackendConfig.endpointFor(
          'https://api.example.test/batting/',
          'analyze-video',
        ),
        Uri.parse('https://api.example.test/batting/analyze-video'),
      );
    });

    test('rejects missing or unsupported backend URLs', () {
      expect(
        () => BackendConfig.endpointFor('', 'validate-video'),
        throwsFormatException,
      );
      expect(
        () => BackendConfig.endpointFor('ftp://backend.test', 'validate-video'),
        throwsFormatException,
      );
    });
  });

  group('AnalysisApiResponse', () {
    test('parses a successful movement-analysis response', () {
      final response = AnalysisApiResponse.parseSuccessful('''
        {
          "status": "success",
          "pose_validation": {"cricket_verified": true},
          "movement_analysis": {
            "frames_analyzed": 4,
            "measurements": {
              "shoulder_line_tilt": {
                "average": 2.5,
                "minimum": 1.0,
                "maximum": 4.0
              }
            }
          }
        }
      ''');

      expect(response['status'], 'success');
      expect(response['pose_validation'], isA<Map>());
      final movement = response['movement_analysis'] as Map;
      expect(movement['frames_analyzed'], 4);
      expect(movement['measurements'], isA<Map>());
    });

    test('surfaces a rejected validation response message', () {
      expect(
        () => AnalysisApiResponse.parseSuccessful('''
          {
            "status": "rejected",
            "message": "Cricket batting could not be verified.",
            "validation": {"valid": false}
          }
        '''),
        throwsA(
          isA<AnalysisRejectedException>().having(
            (error) => error.message,
            'message',
            'Cricket batting could not be verified.',
          ),
        ),
      );
    });
  });

  test('saved analysis data can be reopened with its AI response', () {
    final aiAnalysis = {
      'status': 'success',
      'movement_analysis': {'frames_analyzed': 4},
    };
    final savedDocument = buildAnalysisSaveData(
      stance: 4,
      stroke: 3,
      posture: 5,
      score: 4,
      notes: 'Balanced stance',
      analyzedAt: 'server timestamp',
      aiAnalysis: aiAnalysis,
    );

    final reopened = analysisInitialFromFirestore(savedDocument);

    expect(savedDocument['analysis'], {
      'stance': 4,
      'stroke': 3,
      'posture': 5,
      'score': 4,
      'notes': 'Balanced stance',
      'analyzedAt': 'server timestamp',
    });
    expect(savedDocument['aiAnalysis'], aiAnalysis);
    expect(reopened?['stance'], 4);
    expect(reopened?['aiAnalysis'], aiAnalysis);
  });
}
