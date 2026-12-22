import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

enum AiProvider { gemini, openai }

extension AiProviderMeta on AiProvider {
  String get id => this == AiProvider.gemini ? 'gemini' : 'openai';
  String get label => this == AiProvider.gemini ? 'Google Gemini' : 'OpenAI GPT';
  String get keyHint =>
      this == AiProvider.gemini ? 'AIza...' : 'sk-...';
}

/// Optional cloud AI passport-photo processor supporting user-supplied API keys
/// for Google Gemini and OpenAI GPT image editing.
/// Keys are stored locally in encrypted storage and never sent anywhere else.
class AiPhotoService {
  final _uuid = const Uuid();

  static String buildPassportPrompt({
    String backgroundName = 'pure solid white',
    String? extraInstruction,
  }) {
    final base = StringBuffer(
      'Convert this portrait into a crisp, studio-quality official passport photo. '
      'Center the face and shoulders cleanly with balanced headroom. '
      'Replace the entire background with a clean, flat $backgroundName background with smooth natural hair and shoulder edges. '
      'Balance studio lighting, exposure, and natural skin tones while strictly preserving the exact person\'s facial identity and features without altering their face. '
      'High resolution, sharp, clean, print-ready.',
    );
    if (extraInstruction != null && extraInstruction.trim().isNotEmpty) {
      base.write(' Additional request: ${extraInstruction.trim()}.');
    }
    return base.toString();
  }

  Future<File> editPassportPhoto({
    required File inputFile,
    required AiProvider provider,
    required String apiKey,
    String backgroundName = 'pure solid white',
    String? extraInstruction,
  }) async {
    final trimmedKey = apiKey.trim();
    if (trimmedKey.isEmpty) {
      throw StateError('Please enter your ${provider.label} API key first.');
    }
    final prompt = buildPassportPrompt(
      backgroundName: backgroundName,
      extraInstruction: extraInstruction,
    );
    if (provider == AiProvider.gemini) {
      return _editWithGemini(inputFile, trimmedKey, prompt);
    } else {
      return _editWithOpenAi(inputFile, trimmedKey, prompt);
    }
  }

  Future<File> _editWithGemini(File inputFile, String apiKey, String prompt) async {
    final bytes = await inputFile.readAsBytes();
    final ext = p.extension(inputFile.path).toLowerCase();
    final mime = ext == '.png' ? 'image/png' : 'image/jpeg';

    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.0-flash-exp-image-generation:generateContent?key=$apiKey',
    );
    final body = jsonEncode({
      'contents': [
        {
          'parts': [
            {'text': prompt},
            {
              'inlineData': {
                'mimeType': mime,
                'data': base64Encode(bytes),
              },
            },
          ],
        },
      ],
      'generationConfig': {
        'responseModalities': ['IMAGE', 'TEXT'],
      },
    });

    final resp = await http
        .post(uri, headers: {'Content-Type': 'application/json'}, body: body)
        .timeout(const Duration(seconds: 75));

    if (resp.statusCode != 200) {
      throw StateError('Gemini API error (${resp.statusCode}): ${_extractError(resp.body)}');
    }

    final json = jsonDecode(resp.body) as Map<String, dynamic>;
    final candidates = (json['candidates'] as List?) ?? const [];
    for (final c in candidates) {
      final parts = ((c as Map)['content']?['parts'] as List?) ?? const [];
      for (final part in parts) {
        final inline = (part as Map)['inlineData'] as Map?;
        if (inline != null && inline['data'] != null) {
          final outBytes = base64Decode(inline['data'].toString());
          return _saveTempImage(outBytes, 'gemini_passport');
        }
      }
    }
    throw StateError('Gemini did not return an edited image. Try another photo or prompt.');
  }

  Future<File> _editWithOpenAi(File inputFile, String apiKey, String prompt) async {
    final uri = Uri.parse('https://api.openai.com/v1/images/edits');
    final req = http.MultipartRequest('POST', uri)
      ..headers['Authorization'] = 'Bearer $apiKey'
      ..fields['model'] = 'gpt-image-1'
      ..fields['prompt'] = prompt
      ..fields['size'] = '1024x1024'
      ..files.add(await http.MultipartFile.fromPath('image', inputFile.path));

    final streamed = await req.send().timeout(const Duration(seconds: 75));
    final resp = await http.Response.fromStream(streamed);

    if (resp.statusCode != 200) {
      throw StateError('OpenAI API error (${resp.statusCode}): ${_extractError(resp.body)}');
    }

    final json = jsonDecode(resp.body) as Map<String, dynamic>;
    final data = (json['data'] as List?) ?? const [];
    if (data.isNotEmpty) {
      final item = data.first as Map;
      if (item['b64_json'] != null) {
        return _saveTempImage(base64Decode(item['b64_json'].toString()), 'openai_passport');
      }
      if (item['url'] != null) {
        final imgResp = await http.get(Uri.parse(item['url'].toString()));
        if (imgResp.statusCode == 200) {
          return _saveTempImage(imgResp.bodyBytes, 'openai_passport');
        }
      }
    }
    throw StateError('OpenAI did not return an edited image. Check your API key and model access.');
  }

  Future<File> _saveTempImage(List<int> bytes, String prefix) async {
    final dir = await getTemporaryDirectory();
    final out = File(p.join(dir.path, '${prefix}_${_uuid.v4().substring(0, 8)}.png'));
    await out.writeAsBytes(bytes);
    return out;
  }

  String _extractError(String body) {
    try {
      final j = jsonDecode(body);
      if (j is Map && j['error'] is Map && j['error']['message'] != null) {
        return j['error']['message'].toString();
      }
    } catch (_) {}
    return body.length > 180 ? body.substring(0, 180) : body;
  }
}
