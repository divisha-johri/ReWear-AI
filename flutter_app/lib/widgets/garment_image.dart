import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../services/api_client.dart';
import '../theme/app_colors.dart';

/// Displays a clothing item's base64, authenticated private backend, or network
/// image with a consistent placeholder fallback.
class GarmentImage extends StatefulWidget {
  final String itemId;
  final String imageBase64;
  final String imageUrl;
  final ApiClient? apiClient;
  final double? width;
  final double? height;
  final double borderRadius;
  final BoxFit fit;
  final double iconSize;
  final Color? placeholderColor;
  final Widget? emptyFallback;

  const GarmentImage({
    super.key,
    this.itemId = '',
    this.imageBase64 = '',
    this.imageUrl = '',
    this.apiClient,
    this.width,
    this.height,
    this.borderRadius = 10,
    this.fit = BoxFit.cover,
    this.iconSize = 28,
    this.placeholderColor,
    this.emptyFallback,
  });

  /// Clears cached remote garment image bytes (useful in tests or sign-out).
  static void clearCache() {
    _GarmentImageState._memoryCache.clear();
  }

  @override
  State<GarmentImage> createState() => _GarmentImageState();
}

class _GarmentImageState extends State<GarmentImage> {
  static final Map<String, Uint8List> _memoryCache = <String, Uint8List>{};
  static const int _maxCacheEntries = 100;

  Uint8List? _remoteBytes;
  bool _failedRemoteLoad = false;

  @override
  void initState() {
    super.initState();
    _maybeLoadPrivateImage();
  }

  @override
  void didUpdateWidget(covariant GarmentImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.itemId != widget.itemId ||
        oldWidget.imageUrl != widget.imageUrl ||
        oldWidget.imageBase64 != widget.imageBase64 ||
        oldWidget.apiClient?.authToken != widget.apiClient?.authToken) {
      _remoteBytes = null;
      _failedRemoteLoad = false;
      _maybeLoadPrivateImage();
    }
  }

  static String _resolveWardrobeItemId(String explicitId, String imageUrl) {
    final trimmedId = explicitId.trim();
    if (trimmedId.isNotEmpty && !trimmedId.startsWith('wardrobe_')) {
      return trimmedId;
    }

    final routeMatch =
        RegExp(r'/wardrobe/items/([^/]+)/image').firstMatch(imageUrl);
    if (routeMatch != null) {
      return routeMatch.group(1) ?? '';
    }

    final localMatch =
        RegExp(r'^local://users/[^/]+/items/([^/]+)/').firstMatch(imageUrl);
    if (localMatch != null) {
      return localMatch.group(1) ?? '';
    }

    return '';
  }

  static bool _isPrivateBackendImageUrl(String imageUrl) {
    final trimmed = imageUrl.trim();
    if (trimmed.isEmpty) return false;
    return trimmed.startsWith('local://') ||
        trimmed.startsWith('/wardrobe/items/') ||
        trimmed.contains('/wardrobe/items/');
  }

  String _cacheKey(String itemId) {
    final tokenPrefix = (widget.apiClient?.authToken ?? '').hashCode;
    return '$tokenPrefix|$itemId|${widget.imageUrl}';
  }

  Future<void> _maybeLoadPrivateImage() async {
    if (widget.imageBase64.isNotEmpty) return;

    final api = widget.apiClient;
    if (api == null || api.useMock) return;
    if (!_isPrivateBackendImageUrl(widget.imageUrl) &&
        widget.itemId.trim().isEmpty) {
      return;
    }

    final resolvedId = _resolveWardrobeItemId(widget.itemId, widget.imageUrl);
    if (resolvedId.isEmpty) return;

    // Only hit GET /wardrobe/items/{id}/image when imageUrl indicates an image
    // exists (or a relative/local reference is stored) and we aren't handling
    // an external non-backend http URL.
    if (widget.imageUrl.trim().isEmpty) return;
    if ((widget.imageUrl.startsWith('http://') ||
            widget.imageUrl.startsWith('https://')) &&
        !widget.imageUrl.contains('/wardrobe/items/')) {
      return;
    }

    final key = _cacheKey(resolvedId);
    final cached = _memoryCache[key];
    if (cached != null) {
      if (mounted) {
        setState(() => _remoteBytes = cached);
      }
      return;
    }

    final bytes = await api.fetchClothingImageBytes(resolvedId);
    if (!mounted) return;
    if (bytes == null || bytes.isEmpty) {
      setState(() => _failedRemoteLoad = true);
      return;
    }

    if (_memoryCache.length >= _maxCacheEntries) {
      _memoryCache.remove(_memoryCache.keys.first);
    }
    _memoryCache[key] = bytes;
    setState(() => _remoteBytes = bytes);
  }

  @override
  Widget build(BuildContext context) {
    final Widget fallback =
        widget.emptyFallback ??
        Container(
          width: widget.width,
          height: widget.height,
          decoration: BoxDecoration(
            color: widget.placeholderColor ?? AppColors.lightGreen,
            borderRadius: BorderRadius.circular(widget.borderRadius),
          ),
          child: Center(
            child: Icon(
              Icons.checkroom,
              color: AppColors.forest,
              size: widget.iconSize,
            ),
          ),
        );

    final Widget brokenFallback = Container(
      width: widget.width,
      height: widget.height,
      decoration: BoxDecoration(
        color: AppColors.lightGreen,
        borderRadius: BorderRadius.circular(widget.borderRadius),
      ),
      child: Center(
        child: Icon(
          Icons.broken_image,
          color: AppColors.forest,
          size: widget.iconSize,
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

    if (_remoteBytes != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(widget.borderRadius),
        child: Image.memory(
          _remoteBytes!,
          width: widget.width,
          height: widget.height,
          fit: widget.fit,
          errorBuilder: (_, _, _) => brokenFallback,
        ),
      );
    }

    if (_failedRemoteLoad) {
      return fallback;
    }

    if ((widget.imageUrl.startsWith('http://') ||
            widget.imageUrl.startsWith('https://')) &&
        !widget.imageUrl.contains('/wardrobe/items/')) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(widget.borderRadius),
        child: Image.network(
          widget.imageUrl,
          width: widget.width,
          height: widget.height,
          fit: widget.fit,
          errorBuilder: (_, _, _) => brokenFallback,
        ),
      );
    }

    return fallback;
  }
}
