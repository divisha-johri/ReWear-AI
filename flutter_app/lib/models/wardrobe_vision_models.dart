import '../services/private_image_cache.dart';
import 'clothing_item.dart';

/// Request options for `POST /wardrobe/items/{item_id}/analyze`.
class WardrobeImageAnalyzeRequest {
  final bool applySuggestions;
  final bool includeEmbedding;
  final int colorClusters;
  final String? backbone;

  const WardrobeImageAnalyzeRequest({
    this.applySuggestions = false,
    this.includeEmbedding = true,
    this.colorClusters = 3,
    this.backbone,
  });

  Map<String, dynamic> toJson() {
    final clampedClusters = colorClusters.clamp(1, 5);
    return {
      'apply_suggestions': applySuggestions,
      'include_embedding': includeEmbedding,
      'color_clusters': clampedClusters,
      if (backbone != null && backbone!.trim().isNotEmpty)
        'backbone': backbone!.trim(),
    };
  }
}

/// Availability and metadata for an item's persisted visual embedding
/// returned by `GET /wardrobe/items/{item_id}/embedding`.
class ClothingItemEmbeddingStatus {
  final String itemId;
  final bool exists;
  final String modelVersion;
  final int? embeddingDim;
  final DateTime? extractedAt;

  const ClothingItemEmbeddingStatus({
    required this.itemId,
    required this.exists,
    required this.modelVersion,
    this.embeddingDim,
    this.extractedAt,
  });

  factory ClothingItemEmbeddingStatus.fromJson(Map<String, dynamic> json) {
    final rawDim = json['embedding_dim'];
    return ClothingItemEmbeddingStatus(
      itemId: (json['item_id'] ?? '').toString(),
      exists: json['exists'] == true,
      modelVersion: (json['model_version'] ?? '').toString(),
      embeddingDim: rawDim is num
          ? rawDim.toInt()
          : int.tryParse(rawDim?.toString() ?? ''),
      extractedAt: json['extracted_at'] != null
          ? DateTime.tryParse(json['extracted_at'].toString())
          : null,
    );
  }
}

/// Single category prediction score inside `WardrobeImageAnalysisResponse`.
class VisionTopPrediction {
  final String category;
  final double confidence;

  const VisionTopPrediction({
    required this.category,
    required this.confidence,
  });

  factory VisionTopPrediction.fromJson(Map<String, dynamic> json) {
    final rawConf = json['confidence'];
    return VisionTopPrediction(
      category: (json['category'] ?? '').toString(),
      confidence: rawConf is num
          ? rawConf.toDouble()
          : double.tryParse(rawConf?.toString() ?? '') ?? 0.0,
    );
  }
}

/// Persisted embedding metadata returned alongside `POST /wardrobe/items/{id}/analyze`.
class ClothingItemEmbeddingRecord {
  final String id;
  final String userId;
  final String clothingItemId;
  final String modelName;
  final String modelVersion;
  final int embeddingDim;
  final String? sourceImageRef;
  final DateTime? extractedAt;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const ClothingItemEmbeddingRecord({
    required this.id,
    required this.userId,
    required this.clothingItemId,
    required this.modelName,
    required this.modelVersion,
    this.embeddingDim = 2048,
    this.sourceImageRef,
    this.extractedAt,
    this.createdAt,
    this.updatedAt,
  });

  factory ClothingItemEmbeddingRecord.fromJson(Map<String, dynamic> json) {
    final itemId = (json['clothing_item_id'] ?? '').toString();
    final rawSourceRef = json['source_image_ref']?.toString();
    final sanitizedRef = (rawSourceRef != null && rawSourceRef.isNotEmpty)
        ? PrivateImageCache.sanitizePrivateReference(
            itemId: itemId,
            reference: rawSourceRef,
          )
        : null;
    final rawDim = json['embedding_dim'];

    return ClothingItemEmbeddingRecord(
      id: (json['id'] ?? '').toString(),
      userId: (json['user_id'] ?? '').toString(),
      clothingItemId: itemId,
      modelName: (json['model_name'] ?? 'resnet50').toString(),
      modelVersion: (json['model_version'] ?? '').toString(),
      embeddingDim: rawDim is num
          ? rawDim.toInt()
          : int.tryParse(rawDim?.toString() ?? '') ?? 2048,
      sourceImageRef: sanitizedRef,
      extractedAt: json['extracted_at'] != null
          ? DateTime.tryParse(json['extracted_at'].toString())
          : null,
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'].toString())
          : null,
      updatedAt: json['updated_at'] != null
          ? DateTime.tryParse(json['updated_at'].toString())
          : null,
    );
  }
}

/// Full response matching FastAPI's `WardrobeImageAnalysisResponse`
/// (`POST /wardrobe/items/{item_id}/analyze`).
class WardrobeImageAnalysisResult {
  final String itemId;
  final String category;
  final String predictedCategory;
  final double confidence;
  final bool isUncertain;
  final String backbone;
  final bool hasTrainedHead;
  final List<VisionTopPrediction> topPredictions;
  final String? color;
  final List<String> colorPaletteNames;
  final List<String> dominantHexCodes;
  final bool applied;
  final bool embeddingPersisted;
  final ClothingItemEmbeddingRecord? embeddingRecord;
  final ClothingItem? item;

  const WardrobeImageAnalysisResult({
    required this.itemId,
    required this.category,
    required this.predictedCategory,
    required this.confidence,
    this.isUncertain = false,
    required this.backbone,
    this.hasTrainedHead = false,
    this.topPredictions = const [],
    this.color,
    this.colorPaletteNames = const [],
    this.dominantHexCodes = const [],
    this.applied = false,
    this.embeddingPersisted = false,
    this.embeddingRecord,
    this.item,
  });

  factory WardrobeImageAnalysisResult.fromJson(Map<String, dynamic> json) {
    final rawConf = json['confidence'];
    final rawTopPreds = json['top_predictions'] as List<dynamic>?;
    final rawPalette = json['color_palette_names'] as List<dynamic>?;
    final rawHex = json['dominant_hex_codes'] as List<dynamic>?;
    final rawEmb = json['embedding_record'];
    final rawItem = json['item'];

    return WardrobeImageAnalysisResult(
      itemId: (json['item_id'] ?? '').toString(),
      category: (json['category'] ?? 'uncertain').toString(),
      predictedCategory: (json['predicted_category'] ?? json['category'] ?? '').toString(),
      confidence: rawConf is num
          ? rawConf.toDouble()
          : double.tryParse(rawConf?.toString() ?? '') ?? 0.0,
      isUncertain: json['is_uncertain'] == true,
      backbone: (json['backbone'] ?? '').toString(),
      hasTrainedHead: json['has_trained_head'] == true,
      topPredictions: rawTopPreds != null
          ? rawTopPreds
              .whereType<Map>()
              .map(
                (entry) => VisionTopPrediction.fromJson(
                  Map<String, dynamic>.from(entry),
                ),
              )
              .toList()
          : const [],
      color: json['color']?.toString(),
      colorPaletteNames:
          rawPalette?.map((e) => e.toString()).toList() ?? const [],
      dominantHexCodes: rawHex?.map((e) => e.toString()).toList() ?? const [],
      applied: json['applied'] == true,
      embeddingPersisted: json['embedding_persisted'] == true,
      embeddingRecord: rawEmb is Map
          ? ClothingItemEmbeddingRecord.fromJson(
              Map<String, dynamic>.from(rawEmb),
            )
          : null,
      item: rawItem is Map
          ? ClothingItem.fromJson(Map<String, dynamic>.from(rawItem))
          : null,
    );
  }
}
