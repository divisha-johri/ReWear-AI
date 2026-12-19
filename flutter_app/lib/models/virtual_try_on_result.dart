import 'dart:convert';
import 'dart:typed_data';

/// Typed response returned by FastAPI `POST /try-on`.
class VirtualTryOnResult {
  final String imageDataUri;
  final String mimeType;
  final String engineName;
  final double processingDurationMs;
  final bool isGenerative;
  final int? width;
  final int? height;
  final List<String> warnings;
  final String garmentSource;
  final String? wardrobeItemId;
  final String disclaimer;

  const VirtualTryOnResult({
    required this.imageDataUri,
    required this.mimeType,
    required this.engineName,
    required this.processingDurationMs,
    this.isGenerative = false,
    this.width,
    this.height,
    this.warnings = const [],
    required this.garmentSource,
    this.wardrobeItemId,
    this.disclaimer =
        'Non-generative local 2D garment fitting preview; does not synthesize '
        'photorealistic fabric drape, shadows, lighting, or hidden body geometry.',
  });

  factory VirtualTryOnResult.fromJson(Map<String, dynamic> json) {
    final rawUri = (json['image_data_uri'] ?? '').toString().trim();
    if (rawUri.isEmpty) {
      throw const FormatException('Missing image_data_uri in try-on response.');
    }

    final rawDuration = json['processing_duration_ms'];
    final duration = rawDuration is num
        ? rawDuration.toDouble()
        : double.tryParse(rawDuration?.toString() ?? '') ?? 0.0;

    final rawWidth = json['width'];
    final rawHeight = json['height'];
    final parsedWidth = rawWidth is num
        ? rawWidth.toInt()
        : int.tryParse(rawWidth?.toString() ?? '');
    final parsedHeight = rawHeight is num
        ? rawHeight.toInt()
        : int.tryParse(rawHeight?.toString() ?? '');

    final rawWarnings = json['warnings'];
    final parsedWarnings = rawWarnings is List
        ? rawWarnings
            .map((e) => e?.toString().trim() ?? '')
            .where((e) => e.isNotEmpty)
            .toList()
        : const <String>[];

    final rawItemId = json['wardrobe_item_id']?.toString().trim();

    return VirtualTryOnResult(
      imageDataUri: rawUri,
      mimeType: (json['mime_type'] ?? 'image/png').toString().trim(),
      engineName: (json['engine_name'] ?? 'pose_composite').toString().trim(),
      processingDurationMs: duration < 0 ? 0.0 : duration,
      isGenerative: json['is_generative'] == true,
      width: (parsedWidth != null && parsedWidth > 0) ? parsedWidth : null,
      height: (parsedHeight != null && parsedHeight > 0) ? parsedHeight : null,
      warnings: parsedWarnings,
      garmentSource:
          (json['garment_source'] ?? 'uploaded_image').toString().trim(),
      wardrobeItemId:
          (rawItemId != null && rawItemId.isNotEmpty) ? rawItemId : null,
      disclaimer: (json['disclaimer'] ??
              'Non-generative local 2D garment fitting preview; does not synthesize '
              'photorealistic fabric drape, shadows, lighting, or hidden body geometry.')
          .toString()
          .trim(),
    );
  }

  /// Safely decodes [imageDataUri] into raw image bytes, returning `null`
  /// when the URI or base64 payload is missing or malformed.
  Uint8List? decodedImageBytes() {
    final trimmed = imageDataUri.trim();
    if (!trimmed.startsWith('data:image/') || !trimmed.contains(';base64,')) {
      return null;
    }
    final commaIdx = trimmed.indexOf(',');
    if (commaIdx < 0 || commaIdx >= trimmed.length - 1) {
      return null;
    }
    final payload = trimmed.substring(commaIdx + 1).trim();
    if (payload.isEmpty) {
      return null;
    }
    try {
      final bytes = base64Decode(payload);
      return bytes.isEmpty ? null : bytes;
    } on FormatException {
      return null;
    }
  }
}
