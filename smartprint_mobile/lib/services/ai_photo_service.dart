import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

enum AiProvider { removebg, gemini, openai }

extension AiProviderMeta on AiProvider {
  String get id {
    switch (this) {
      case AiProvider.removebg:
        return 'removebg';
      case AiProvider.gemini:
        return 'gemini';
      case AiProvider.openai:
        return 'openai';
    }
  }

  String get label {
    switch (this) {
      case AiProvider.removebg:
        return 'remove.bg';
      case AiProvider.gemini:
        return 'Google Gemini';
      case AiProvider.openai:
        return 'OpenAI GPT';
    }
  }

  String get keyHint {
    switch (this) {
      case AiProvider.removebg:
        return 'remove.bg API key (50 free/mo)';
      case AiProvider.gemini:
        return 'AIza...';
      case AiProvider.openai:
        return 'sk-...';
    }
  }

  static AiProvider fromId(String? id) {
    switch (id) {
      case 'removebg':
        return AiProvider.removebg;
      case 'openai':
        return AiProvider.openai;
      case 'gemini':
      default:
        return AiProvider.gemini;
    }
  }
}

/// Cloud passport background removal & studio processing supporting:
/// - remove.bg API (recommended for instant transparent cutout + 100% real face preservation)
/// - Google Gemini image editing (with automatic active model discovery / fallback)
/// - OpenAI GPT (`gpt-image-1`)
class AiPhotoService {
  final _uuid = const Uuid();

  /// Active Gemini native image editing model slugs (ordered by preference).
  static const List<String> _geminiImageModels = [
    'gemini-2.5-flash-image',
    'gemini-2.5-flash-image-preview',
    'gemini-2.0-flash-preview-image-generation',
    'gemini-3-pro-image-preview',
  ];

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
    if (provider == AiProvider.removebg) {
      return _removeBgWithApi(inputFile, trimmedKey);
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

  /// Calls remove.bg v1.0 REST API to return a crisp transparent PNG cutout.
  /// Leaving bg transparent lets Photo Studio swap White/Blue/Grey/Red colors
  /// instantaneously offline without spending another API credit!
  Future<File> _removeBgWithApi(File inputFile, String apiKey) async {
    final uri = Uri.parse('https://api.remove.bg/v1.0/removebg');
    final req = http.MultipartRequest('POST', uri)
      ..headers['X-Api-Key'] = apiKey
      ..fields['size'] = 'auto'
      ..fields['type'] = 'person'
      ..fields['format'] = 'png'
      ..files.add(await http.MultipartFile.fromPath('image_file', inputFile.path));

    final streamed = await req.send().timeout(const Duration(seconds: 60));
    final resp = await http.Response.fromStream(streamed);

    if (resp.statusCode != 200) {
      throw StateError('remove.bg error (${resp.statusCode}): ${_extractRemoveBgError(resp.body)}');
    }
    if (resp.bodyBytes.isEmpty) {
      throw StateError('remove.bg returned an empty image.');
    }
    return _saveTempImage(resp.bodyBytes, 'removebg_cutout');
  }

  Future<File> _editWithGemini(File inputFile, String apiKey, String prompt) async {
    final bytes = await inputFile.readAsBytes();
    final ext = p.extension(inputFile.path).toLowerCase();
    final mime = ext == '.png' ? 'image/png' : 'image/jpeg';

    final candidates = List<String>.from(_geminiImageModels);
    String? lastError;
    int? lastStatus;

    for (var idx = 0; idx < candidates.length; idx++) {
      final model = candidates[idx];
      final res = await _callGeminiModel(model, apiKey, prompt, mime, bytes);
      if (res.file != null) return res.file!;
      lastStatus = res.statusCode;
      lastError = res.errorMessage;

      // If first hardcoded models 404, query ListModels dynamically once to find
      // whichever image-generation model is enabled for this API key.
      if (idx == 0 && res.statusCode == 404) {
        final discovered = await _discoverGeminiImageModels(apiKey);
        for (final m in discovered) {
          if (!candidates.contains(m)) candidates.add(m);
        }
      } else if (res.statusCode != 404 && res.statusCode != 400) {
        // Non-model error (e.g. invalid API key 401/403 or quota 429) — stop immediately.
        break;
      }
    }

    throw StateError('Gemini API error (${lastStatus ?? 400}): ${lastError ?? "Model unavailable"}');
  }

  Future<({File? file, int statusCode, String? errorMessage})> _callGeminiModel(
    String model,
    String apiKey,
    String prompt,
    String mime,
    List<int> imageBytes,
  ) async {
    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent?key=$apiKey',
    );
    final body = jsonEncode({
      'contents': [
        {
          'parts': [
            {'text': prompt},
            {
              'inlineData': {
                'mimeType': mime,
                'data': base64Encode(imageBytes),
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
      return (file: null, statusCode: resp.statusCode, errorMessage: _extractError(resp.body));
    }

    final json = jsonDecode(resp.body) as Map<String, dynamic>;
    final candidates = (json['candidates'] as List?) ?? const [];
    for (final c in candidates) {
      final parts = ((c as Map)['content']?['parts'] as List?) ?? const [];
      for (final part in parts) {
        final map = part as Map;
        final inline = (map['inlineData'] ?? map['inline_data']) as Map?;
        if (inline != null && inline['data'] != null) {
          final outBytes = base64Decode(inline['data'].toString());
          return (
            file: await _saveTempImage(outBytes, 'gemini_passport'),
            statusCode: 200,
            errorMessage: null,
          );
        }
      }
    }
    return (
      file: null,
      statusCode: 200,
      errorMessage: 'Gemini did not return an edited image. Try remove.bg or another photo.',
    );
  }

  Future<List<String>> _discoverGeminiImageModels(String apiKey) async {
    try {
      final uri = Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models?key=$apiKey',
      );
      final resp = await http.get(uri).timeout(const Duration(seconds: 12));
      if (resp.statusCode != 200) return const [];
      final decoded = jsonDecode(resp.body);
      if (decoded is! Map) return const [];
      final models = (decoded['models'] as List?) ?? const [];
      final matches = <String>[];
      for (final m in models) {
        if (m is! Map) continue;
        final fullName = (m['name'] ?? '').toString();
        final shortName = fullName.startsWith('models/') ? fullName.substring(7) : fullName;
        final methods = (m['supportedGenerationMethods'] as List?)?.map((e) => '$e').toList() ?? [];
        if (methods.contains('generateContent') && shortName.toLowerCase().contains('image')) {
          matches.add(shortName);
        }
      }
      return matches;
    } catch (_) {
      return const [];
    }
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

  String _extractRemoveBgError(String body) {
    try {
      final j = jsonDecode(body);
      if (j is Map && j['errors'] is List && (j['errors'] as List).isNotEmpty) {
        final first = (j['errors'] as List).first;
        if (first is Map && first['title'] != null) {
          return first['title'].toString();
        }
      }
    } catch (_) {}
    return _extractError(body);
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
