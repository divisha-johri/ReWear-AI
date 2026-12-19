import 'dart:typed_data';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import 'core/wardrobe_constants.dart';
import 'models/virtual_try_on_result.dart';
import 'services/api_client.dart';
import 'services/local_wardrobe_storage.dart';
import 'theme/app_colors.dart';
import 'theme/app_theme.dart';
import 'widgets/garment_image.dart';
import 'widgets/image_source_sheet.dart';
import 'widgets/rewear_components.dart';
import 'widgets/ui_feedback.dart';

class VirtualTryOnPage extends StatefulWidget {
  final ApiClient? apiClient;
  final bool isAuthenticated;
  final Future<void> Function()? onSessionExpired;

  const VirtualTryOnPage({
    super.key,
    this.apiClient,
    this.isAuthenticated = false,
    this.onSessionExpired,
  });

  @override
  State<VirtualTryOnPage> createState() => _VirtualTryOnPageState();
}

class _VirtualTryOnPageState extends State<VirtualTryOnPage> {
  final ImagePicker _picker = ImagePicker();

  Uint8List? _personImageBytes;
  String? _personFilename;
  Uint8List? _garmentImageBytes;
  String? _garmentFilename;
  String? _selectedWardrobeId;
  String? _selectedCategory;

  List<Map<String, dynamic>> _wardrobeItems = [];
  bool _loadingWardrobe = true;

  bool _consent = false;
  bool _loading = false;
  VirtualTryOnResult? _tryOnResult;
  Uint8List? _previewBytes;
  String? _statusMessage;
  String? _errorMessage;

  bool get _hasAuthClient =>
      widget.isAuthenticated &&
      widget.apiClient != null &&
      (widget.apiClient!.authToken?.trim().isNotEmpty ?? false);

  bool get _hasGarmentSource =>
      (_selectedWardrobeId != null && _selectedWardrobeId!.isNotEmpty) ||
      (_garmentImageBytes != null && _garmentImageBytes!.isNotEmpty);

  @override
  void initState() {
    super.initState();
    _loadWardrobe();
  }

  @override
  void didUpdateWidget(covariant VirtualTryOnPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isAuthenticated != oldWidget.isAuthenticated ||
        widget.apiClient != oldWidget.apiClient) {
      _loadWardrobe();
    }
  }

  @override
  void dispose() {
    _personImageBytes = null;
    _garmentImageBytes = null;
    _previewBytes = null;
    super.dispose();
  }

  Future<void> _loadWardrobe() async {
    if (mounted) {
      setState(() => _loadingWardrobe = true);
    }

    try {
      List<Map<String, dynamic>> items;
      if (_hasAuthClient) {
        try {
          final remote = await widget.apiClient!.getWardrobe(limit: 100);
          items = remote.map((e) => e.toLocalMap()).toList();
        } on ApiException catch (e) {
          if (e.isUnauthorized) {
            await widget.onSessionExpired?.call();
          }
          items = await LocalWardrobeStorage.loadWardrobe();
        } catch (_) {
          items = await LocalWardrobeStorage.loadWardrobe();
        }
      } else {
        items = await LocalWardrobeStorage.loadWardrobe();
      }
      if (!mounted) return;
      setState(() {
        _wardrobeItems = items;
        _loadingWardrobe = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingWardrobe = false);
    }
  }

  Future<void> _selectPersonImage() async {
    final picked = await pickGarmentImage(context, _picker);
    if (picked == null || !mounted) return;
    if (picked.bytes.length > maxUploadImageBytes) {
      AppFeedback.showError(
        context,
        'Person photo exceeds the 5 MB upload limit.',
      );
      return;
    }
    setState(() {
      _personImageBytes = picked.bytes;
      _personFilename = picked.filename;
      _tryOnResult = null;
      _previewBytes = null;
      _statusMessage = null;
      _errorMessage = null;
    });
    AppFeedback.showSuccess(context, 'Personal photo ready for try-on.');
  }

  Future<void> _selectGarmentImage() async {
    final picked = await pickGarmentImage(context, _picker);
    if (picked == null || !mounted) return;
    if (picked.bytes.length > maxUploadImageBytes) {
      AppFeedback.showError(
        context,
        'Garment photo exceeds the 5 MB upload limit.',
      );
      return;
    }
    setState(() {
      _garmentImageBytes = picked.bytes;
      _garmentFilename = picked.filename;
      _selectedWardrobeId = null;
      _tryOnResult = null;
      _previewBytes = null;
      _statusMessage = null;
      _errorMessage = null;
    });
    AppFeedback.showSuccess(context, 'Garment photo selected.');
  }

  void _resetSelection() {
    setState(() {
      _personImageBytes = null;
      _personFilename = null;
      _garmentImageBytes = null;
      _garmentFilename = null;
      _selectedWardrobeId = null;
      _selectedCategory = null;
      _consent = false;
      _tryOnResult = null;
      _previewBytes = null;
      _statusMessage = null;
      _errorMessage = null;
    });
  }

  String _friendlyErrorMessage(ApiException e) {
    switch (e.statusCode) {
      case 401:
        return 'Your session has expired. Please sign in again.';
      case 403:
        return 'Your account is inactive or lacks access for Virtual Try-On.';
      case 400:
        final cleaned = e.message.trim();
        return cleaned.isNotEmpty
            ? cleaned
            : 'Please check your photos, garment selection, and consent.';
      case 404:
        return 'Selected wardrobe item or its stored image could not be found.';
      case 413:
        return 'Uploaded image exceeds the 5 MB limit. Choose a smaller photo.';
      case 415:
        return 'Unsupported image format. Please use a JPEG, PNG, or WebP photo.';
      case 422:
        final cleaned = e.message.trim();
        return cleaned.isNotEmpty
            ? cleaned
            : 'Selected garment or category could not be processed.';
      case 429:
        return 'Too many try-on requests. Please wait a moment before retrying.';
      case 503:
        return 'Local Virtual Try-On service is currently unavailable or disabled on the server.';
      case 504:
        return 'Virtual Try-On processing timed out on the server. Please retry.';
      case 502:
        return 'Received a malformed preview image from the server. Please retry.';
      default:
        if (e.isTimeout) {
          return 'Virtual Try-On request timed out. Please check the server and retry.';
        }
        if (e.isNetworkError) {
          return 'Unable to reach the ReWear AI backend. Check your connection and retry.';
        }
        return 'Could not complete Virtual Try-On request. Please retry.';
    }
  }

  Future<void> generateOutfit() async {
    if (_personImageBytes == null ||
        _personImageBytes!.isEmpty ||
        !_hasGarmentSource) {
      setState(() {
        _errorMessage =
            'Please upload your photo and select a wardrobe item or upload a garment photo.';
      });
      return;
    }

    if (!_consent) {
      setState(() {
        _errorMessage = 'Please provide consent before continuing.';
      });
      return;
    }

    if (!_hasAuthClient) {
      setState(() {
        _statusMessage = null;
        _tryOnResult = null;
        _previewBytes = null;
        _errorMessage =
            'Please sign in to your ReWear AI account to generate a local Virtual Try-On preview.';
      });
      return;
    }

    setState(() {
      _loading = true;
      _errorMessage = null;
      _statusMessage = null;
      _tryOnResult = null;
      _previewBytes = null;
    });

    try {
      final result = await widget.apiClient!.requestVirtualTryOn(
        personImageBytes: _personImageBytes!,
        personFilename: _personFilename,
        garmentItemId: _selectedWardrobeId,
        garmentImageBytes:
            _selectedWardrobeId == null ? _garmentImageBytes : null,
        garmentFilename:
            _selectedWardrobeId == null ? _garmentFilename : null,
        garmentCategory: _selectedCategory,
        consent: true,
        outputFormat: 'PNG',
      );

      final decoded = result.decodedImageBytes();
      if (decoded == null || decoded.isEmpty) {
        if (!mounted) return;
        setState(() {
          _errorMessage =
              'Received a malformed preview image from the server. Please retry.';
        });
        return;
      }

      if (!mounted) return;
      setState(() {
        _tryOnResult = result;
        _previewBytes = decoded;
        _statusMessage = 'Local 2D fitting preview generated.';
      });
      AppFeedback.showSuccess(context, 'Local fitting preview is ready.');
    } on ApiException catch (e) {
      if (!mounted) return;
      final friendly = _friendlyErrorMessage(e);
      setState(() {
        _errorMessage = friendly;
      });
      AppFeedback.showError(context, friendly);
      if (e.isUnauthorized) {
        await widget.onSessionExpired?.call();
      }
    } catch (_) {
      if (!mounted) return;
      const msg = 'Could not complete Virtual Try-On request. Please retry.';
      setState(() {
        _errorMessage = msg;
      });
      AppFeedback.showError(context, msg);
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool hasAnyInput = _personImageBytes != null ||
        _hasGarmentSource ||
        _consent ||
        _tryOnResult != null;

    return SafeSplashScope(
      child: Scaffold(
        backgroundColor: AppColors.cream,
        appBar: AppBar(
          title: const Text('Virtual Try-On'),
          actions: [
            if (hasAnyInput)
              IconButton(
                onPressed: _loading ? null : _resetSelection,
                icon: const Icon(Icons.restart_alt),
                tooltip: 'Clear selections',
              ),
          ],
        ),
        body: ResponsiveBody(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                EditorialHeroBanner(
                  backgroundColor: AppColors.forestDeep,
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: AppColors.white.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Icon(
                              Icons.accessibility_new_rounded,
                              color: AppColors.sage,
                              size: 24,
                            ),
                          ),
                          const SizedBox(width: 12),
                          const Expanded(
                            child: Text(
                              'Try Before You Wear',
                              style: TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w700,
                                color: AppColors.cream,
                                letterSpacing: -0.3,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'Upload your photo and choose a wardrobe item or garment photo to generate a local 2D fitting preview.',
                        style: TextStyle(
                          color: AppColors.cream.withValues(alpha: 0.78),
                          fontSize: 13,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),

                AppStatusBanner(
                  kind: _hasAuthClient ? FeedbackKind.info : FeedbackKind.warning,
                  message: _hasAuthClient
                      ? 'Connected to local FastAPI Virtual Try-On (${widget.apiClient!.baseUrl}). '
                          'Uploaded personal photos stay in memory for this preview only and are not saved permanently.'
                      : 'Sign in required to run local Virtual Try-On previews against your account.',
                ),
                const SizedBox(height: 20),

                EditorialCard(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const AppSectionHeader(
                        kicker: 'Step 01',
                        title: '1. Upload Your Photo',
                        subtitle:
                            'JPEG, PNG, or WebP (up to 5 MB) • Processed in memory only',
                      ),
                      const SizedBox(height: 12),
                      if (_personImageBytes != null) ...[
                        ClipRRect(
                          borderRadius: BorderRadius.circular(14),
                          child: Container(
                            color: AppColors.warmBeige.withValues(alpha: 0.5),
                            height: 200,
                            child: Image.memory(
                              _personImageBytes!,
                              fit: BoxFit.contain,
                              errorBuilder: (_, _, _) => const Center(
                                child: Text('Photo selected successfully.'),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      OutlinedButton.icon(
                        onPressed: _loading ? null : _selectPersonImage,
                        icon: const Icon(Icons.person_outline, size: 18),
                        label: Text(
                          _personImageBytes == null
                              ? 'Choose Your Photo'
                              : 'Change Your Photo',
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),

                EditorialCard(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      AppSectionHeader(
                        kicker: 'Step 02',
                        title: '2. Choose One Garment',
                        subtitle: _selectedWardrobeId != null
                            ? '1 saved wardrobe item selected'
                            : (_garmentImageBytes != null
                                ? '1 direct garment photo selected'
                                : 'Pick a wardrobe item or upload a garment photo'),
                      ),
                      const SizedBox(height: 12),
                      if (_loadingWardrobe)
                        const Padding(
                          padding: EdgeInsets.all(16),
                          child: Center(
                            child: CircularProgressIndicator(
                              color: AppColors.forest,
                            ),
                          ),
                        )
                      else if (_wardrobeItems.isEmpty)
                        const AppEmptyState(
                          icon: Icons.checkroom_outlined,
                          title: 'No saved wardrobe items',
                          message:
                              'Add clothes in Wardrobe or pick a garment photo below.',
                        )
                      else
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 240),
                          child: Material(
                            color: AppColors.surfaceWarm,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                              side: const BorderSide(color: AppColors.border),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: ListView.separated(
                              shrinkWrap: true,
                              itemCount: _wardrobeItems.length,
                              separatorBuilder: (_, _) => const Divider(),
                              itemBuilder: (context, index) {
                                final item = _wardrobeItems[index];
                                final id = item['id']?.toString() ?? '';
                                final name = item['name']?.toString() ?? 'Item';
                                final category =
                                    item['category']?.toString() ?? '';
                                final imageBase64 =
                                    item['imageBase64']?.toString() ?? '';
                                final isSelected = _selectedWardrobeId == id;

                                return CheckboxListTile(
                                  value: isSelected,
                                  activeColor: AppColors.forest,
                                  secondary: GarmentImage(
                                    itemId: id,
                                    apiClient: widget.apiClient,
                                    imageBase64: imageBase64,
                                    imageUrl:
                                        item['imageUrl']?.toString() ??
                                            item['image_url']?.toString() ??
                                            '',
                                    width: 46,
                                    height: 46,
                                    borderRadius: 10,
                                    iconSize: 20,
                                  ),
                                  title: Text(
                                    name,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.charcoal,
                                    ),
                                  ),
                                  subtitle: Text(category),
                                  onChanged: _loading || id.isEmpty
                                      ? null
                                      : (checked) {
                                          setState(() {
                                            if (checked == true) {
                                              _selectedWardrobeId = id;
                                              _garmentImageBytes = null;
                                              _garmentFilename = null;
                                            } else {
                                              _selectedWardrobeId = null;
                                            }
                                            _tryOnResult = null;
                                            _previewBytes = null;
                                            _statusMessage = null;
                                            _errorMessage = null;
                                          });
                                        },
                                );
                              },
                            ),
                          ),
                        ),
                      const SizedBox(height: 12),
                      if (_garmentImageBytes != null) ...[
                        ClipRRect(
                          borderRadius: BorderRadius.circular(14),
                          child: Container(
                            color: AppColors.warmBeige.withValues(alpha: 0.5),
                            height: 140,
                            child: Image.memory(
                              _garmentImageBytes!,
                              fit: BoxFit.contain,
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                      ],
                      OutlinedButton.icon(
                        onPressed: _loading ? null : _selectGarmentImage,
                        icon: const Icon(Icons.photo_library_outlined, size: 18),
                        label: Text(
                          _garmentImageBytes == null
                              ? 'Or Upload a Garment Photo'
                              : 'Change Uploaded Garment Photo',
                        ),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String?>(
                        initialValue: _selectedCategory,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Garment Category (optional)',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: [
                          const DropdownMenuItem<String?>(
                            value: null,
                            child: Text(
                              'Auto / Wardrobe item default',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          ...mvpClothingCategories.map(
                            (cat) => DropdownMenuItem<String?>(
                              value: cat,
                              child: Text(
                                categoryDisplayNames[cat] ?? cat,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ],
                        onChanged: _loading
                            ? null
                            : (val) => setState(() => _selectedCategory = val),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),

                EditorialCard(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  color: AppColors.surfaceWarm,
                  child: CheckboxListTile(
                    value: _consent,
                    activeColor: AppColors.forest,
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'I consent to processing my uploaded photo for local virtual try-on preview.',
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500),
                    ),
                    onChanged: _loading
                        ? null
                        : (value) {
                            setState(() {
                              _consent = value ?? false;
                              _errorMessage = null;
                            });
                          },
                  ),
                ),
                const SizedBox(height: 18),

                ElevatedButton.icon(
                  onPressed: _loading ? null : generateOutfit,
                  icon: const Icon(Icons.auto_awesome, size: 18),
                  label: Text(
                    _loading ? 'Generating...' : 'Request Virtual Try-On',
                  ),
                ),

                if (_loading) ...[
                  const SizedBox(height: 20),
                  const AppLoadingState(
                    message: 'Generating local 2D fitting preview...',
                  ),
                ],

                if (_statusMessage != null) ...[
                  const SizedBox(height: 16),
                  AppStatusBanner(
                    kind: FeedbackKind.success,
                    message: _statusMessage!,
                  ),
                ],

                if (_errorMessage != null) ...[
                  const SizedBox(height: 16),
                  AppStatusBanner(
                    kind: FeedbackKind.error,
                    message: _errorMessage!,
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _loading ? null : generateOutfit,
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('Retry Try-On'),
                  ),
                ],

                if (_tryOnResult != null && _previewBytes != null) ...[
                  const SizedBox(height: 24),
                  EditorialCard(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const AppSectionHeader(title: 'Your Fitting Preview'),
                        const SizedBox(height: 12),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(14),
                          child: Image.memory(
                            _previewBytes!,
                            fit: BoxFit.contain,
                            errorBuilder: (_, _, _) => const Text(
                              'Could not decode the preview image.',
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            EditorialPillBadge(
                              label: 'Engine: ${_tryOnResult!.engineName}',
                              backgroundColor: AppColors.sageSoft,
                              foregroundColor: AppColors.forestDeep,
                            ),
                            EditorialPillBadge(
                              label:
                                  '${_tryOnResult!.processingDurationMs.toStringAsFixed(0)} ms',
                              backgroundColor: AppColors.warmBeige,
                              foregroundColor: AppColors.charcoal,
                            ),
                            if (_tryOnResult!.width != null &&
                                _tryOnResult!.height != null)
                              EditorialPillBadge(
                                label:
                                    '${_tryOnResult!.width}×${_tryOnResult!.height}',
                                backgroundColor: AppColors.warmBeige,
                                foregroundColor: AppColors.charcoal,
                              ),
                            EditorialPillBadge(
                              label: _tryOnResult!.isGenerative
                                  ? 'Generative'
                                  : 'Non-generative 2D preview',
                              backgroundColor: AppColors.warmBeige,
                              foregroundColor: AppColors.charcoal,
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        AppStatusBanner(
                          kind: FeedbackKind.info,
                          message: _tryOnResult!.disclaimer,
                        ),
                        if (_tryOnResult!.warnings.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          ..._tryOnResult!.warnings.map(
                            (warning) => Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Icon(
                                    Icons.info_outline,
                                    size: 16,
                                    color: AppColors.olive,
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      warning,
                                      style: const TextStyle(
                                        fontSize: 12.5,
                                        color: AppColors.mutedText,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
