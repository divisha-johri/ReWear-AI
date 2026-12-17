import 'dart:convert';
import 'dart:typed_data';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../services/api_client.dart';
import '../services/private_image_cache.dart';
import '../theme/app_colors.dart';

enum _PrivateImageStatus {
  idle,
  loading,
  loaded,
  missing,
  error,
}

/// Displays a clothing item's offline base64 image, authenticated private backend
/// image (`GET /wardrobe/items/{id}/image` or `GET /purchase-checks/{id}/image`),
/// or external HTTP(S) image with neutral studio placeholders and loading/error states.
class GarmentImage extends StatefulWidget {
  static void clearCache() => PrivateImageCache.instance.clear();

  final String? itemId;
  final String? purchaseCheckId;
  final ApiClient? apiClient;
  final PrivateImageCache? imageCache;
  final String imageBase64;
  final String imageUrl;
  final double? width;
  final double? height;
  final double borderRadius;
  final BoxFit fit;
  final double iconSize;
  final Color? placeholderColor;
  final Widget? emptyFallback;
  final Widget? loadingFallback;
  final Widget? errorFallback;

  const GarmentImage({
    super.key,
    this.itemId,
    this.purchaseCheckId,
    this.apiClient,
    this.imageCache,
    this.imageBase64 = '',
    this.imageUrl = '',
    this.width,
    this.height,
    this.borderRadius = 14,
    this.fit = BoxFit.cover,
    this.iconSize = 28,
    this.placeholderColor,
    this.emptyFallback,
    this.loadingFallback,
    this.errorFallback,
  });

  @override
  State<GarmentImage> createState() => _GarmentImageState();
}

class _GarmentImageState extends State<GarmentImage> {
  _PrivateImageStatus _status = _PrivateImageStatus.idle;
  Uint8List? _privateBytes;
  int _requestGeneration = 0;
  String? _lastAuthToken;
  String? _lastBaseUrl;
  bool? _lastUseMock;

  PrivateImageCache get _cache =>
      widget.imageCache ?? PrivateImageCache.instance;

  @override
  void initState() {
    super.initState();
    _syncSource();
  }

  @override
  void didUpdateWidget(covariant GarmentImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final authChanged = widget.apiClient?.authToken != _lastAuthToken;
    final baseChanged = widget.apiClient?.baseUrl != _lastBaseUrl;
    final mockChanged = widget.apiClient?.useMock != _lastUseMock;
    if (oldWidget.itemId != widget.itemId ||
        oldWidget.purchaseCheckId != widget.purchaseCheckId ||
        oldWidget.imageUrl != widget.imageUrl ||
        oldWidget.imageBase64 != widget.imageBase64 ||
        oldWidget.apiClient != widget.apiClient ||
        oldWidget.imageCache != widget.imageCache ||
        authChanged ||
        baseChanged ||
        mockChanged) {
      _syncSource();
    }
  }

  (bool isPurchaseCheck, String targetId) _resolvePrivateTarget() {
    final explicitPcId = widget.purchaseCheckId?.trim() ?? '';
    if (explicitPcId.isNotEmpty) {
      return (true, explicitPcId);
    }
    final url = widget.imageUrl.trim();
    final pcMatch = RegExp(
      r'/purchase-checks/([^/?#]+)/image(?:\?.*)?$',
    ).firstMatch(url);
    if (pcMatch != null) {
      return (true, pcMatch.group(1) ?? '');
    }

    final explicitItemId = widget.itemId?.trim() ?? '';
    if (explicitItemId.isNotEmpty) {
      return (false, explicitItemId);
    }
    final itemMatch = RegExp(
      r'/wardrobe/items/([^/?#]+)/image(?:\?.*)?$',
    ).firstMatch(url);
    return (false, itemMatch?.group(1) ?? '');
  }

  bool _isPrivateImageReference(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return false;
    if (trimmed.startsWith('local://')) return true;

    final relativePattern = RegExp(
      r'^/(wardrobe/items|purchase-checks)/[^/?#]+/image(?:\?.*)?$',
    );
    if (relativePattern.hasMatch(trimmed)) return true;

    final baseUrl = widget.apiClient?.baseUrl;
    if (baseUrl != null &&
        baseUrl.isNotEmpty &&
        (trimmed.startsWith('$baseUrl/wardrobe/items/') ||
            trimmed.startsWith('$baseUrl/purchase-checks/')) &&
        trimmed.endsWith('/image')) {
      return true;
    }
    return false;
  }

  bool _isExternalHttpUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      return false;
    }
    return !_isPrivateImageReference(trimmed);
  }

  void _syncSource() {
    _requestGeneration++;
    _lastAuthToken = widget.apiClient?.authToken;
    _lastBaseUrl = widget.apiClient?.baseUrl;
    _lastUseMock = widget.apiClient?.useMock;

    if (widget.imageBase64.isNotEmpty) {
      _status = _PrivateImageStatus.idle;
      _privateBytes = null;
      return;
    }

    final url = widget.imageUrl.trim();
    if (!_isPrivateImageReference(url)) {
      _status = _PrivateImageStatus.idle;
      _privateBytes = null;
      return;
    }

    final client = widget.apiClient;
    final (isPurchaseCheck, effectiveId) = _resolvePrivateTarget();
    final cacheItemKey = isPurchaseCheck ? 'pc:$effectiveId' : effectiveId;
    final canFetchPrivate =
        client != null &&
        !client.useMock &&
        (client.authToken?.isNotEmpty ?? false) &&
        effectiveId.isNotEmpty &&
        !effectiveId.startsWith('wardrobe_');

    if (!canFetchPrivate) {
      _status = _PrivateImageStatus.missing;
      _privateBytes = null;
      return;
    }

    final cacheKey = PrivateImageCache.keyForClient(
      baseUrl: client.baseUrl,
      authToken: client.authToken,
      itemId: cacheItemKey,
      reference: url,
    );

    final cachedBytes = _cache.get(cacheKey);
    if (cachedBytes != null && cachedBytes.isNotEmpty) {
      _privateBytes = cachedBytes;
      _status = _PrivateImageStatus.loaded;
      return;
    }

    _privateBytes = null;
    _status = _PrivateImageStatus.loading;
    final currentGeneration = _requestGeneration;

    _cache
        .getOrFetch(
          cacheKey,
          itemId: cacheItemKey,
          loader: () => isPurchaseCheck
              ? client.getPurchaseCheckImage(effectiveId)
              : client.getWardrobeItemImage(effectiveId),
        )
        .then((bytes) {
          if (!mounted || currentGeneration != _requestGeneration) return;
          if (bytes == null || bytes.isEmpty) {
            setState(() {
              _privateBytes = null;
              _status = _PrivateImageStatus.missing;
            });
            return;
          }
          setState(() {
            _privateBytes = bytes;
            _status = _PrivateImageStatus.loaded;
          });
        })
        .catchError((Object err) {
          if (!mounted || currentGeneration != _requestGeneration) return;
          final isMissing = err is ApiException && err.statusCode == 404;
          setState(() {
            _privateBytes = null;
            _status = isMissing
                ? _PrivateImageStatus.missing
                : _PrivateImageStatus.error;
          });
        });
  }

  Widget _buildBoxPlaceholder(Widget inner) {
    final bg = widget.placeholderColor ?? AppColors.warmIvory;
    return Container(
      width: widget.width,
      height: widget.height,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(widget.borderRadius),
        border: Border.all(color: AppColors.border.withValues(alpha: 0.7)),
      ),
      child: Center(child: inner),
    );
  }

  @override
  Widget build(BuildContext context) {
    final Widget fallback =
        widget.emptyFallback ??
        _buildBoxPlaceholder(
          Icon(
            Icons.checkroom,
            color: AppColors.mutedTaupe,
            size: widget.iconSize,
          ),
        );

    final Widget brokenFallback =
        widget.errorFallback ??
        _buildBoxPlaceholder(
          Icon(
            Icons.broken_image,
            color: AppColors.mutedTaupe,
            size: widget.iconSize,
          ),
        );

    final Widget loadingView =
        widget.loadingFallback ??
        _buildBoxPlaceholder(
          SizedBox(
            width: widget.iconSize * 0.7,
            height: widget.iconSize * 0.7,
            child: const CircularProgressIndicator(
              strokeWidth: 2,
              color: AppColors.deepForest,
            ),
          ),
        );
    if (widget.imageBase64.isNotEmpty) {
      try {
        final rawBase64 = widget.imageBase64.contains(',')
            ? widget.imageBase64.split(',').last
            : widget.imageBase64;
        return ClipRRect(
          borderRadius: BorderRadius.circular(widget.borderRadius),
          child: Image.memory(
            base64Decode(rawBase64),
            width: widget.width,
            height: widget.height,
            fit: widget.fit,
            errorBuilder: (_, _, _) => brokenFallback,
          ),
        );
      } catch (_) {
        return fallback;
      }
    }

    final url = widget.imageUrl.trim();
    if (_isPrivateImageReference(url)) {
      switch (_status) {
        case _PrivateImageStatus.loading:
          return loadingView;
        case _PrivateImageStatus.loaded:
          final bytes = _privateBytes;
          if (bytes == null || bytes.isEmpty) return fallback;
          return ClipRRect(
            borderRadius: BorderRadius.circular(widget.borderRadius),
            child: Image.memory(
              bytes,
              width: widget.width,
              height: widget.height,
              fit: widget.fit,
              errorBuilder: (_, _, _) => brokenFallback,
            ),
          );
        case _PrivateImageStatus.error:
          return brokenFallback;
        case _PrivateImageStatus.missing:
        case _PrivateImageStatus.idle:
          return fallback;
      }
    }

    if (_isExternalHttpUrl(url)) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(widget.borderRadius),
        child: Image.network(
          url,
          width: widget.width,
          height: widget.height,
          fit: widget.fit,
          loadingBuilder: (context, child, loadingProgress) {
            if (loadingProgress == null) return child;
            return loadingView;
          },
          errorBuilder: (_, _, _) => brokenFallback,
        ),
      );
    }

    return fallback;
  }
}
