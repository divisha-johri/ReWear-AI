import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';

import 'core/api_config.dart';
import 'services/local_wardrobe_storage.dart';
import 'theme/app_colors.dart';
import 'theme/app_theme.dart';
import 'widgets/garment_image.dart';
import 'widgets/ui_feedback.dart';

class VirtualTryOnPage extends StatefulWidget {
  final http.Client? httpClient;
  final String? tryOnEndpoint;

  const VirtualTryOnPage({
    super.key,
    this.httpClient,
    this.tryOnEndpoint,
  });

  @override
  State<VirtualTryOnPage> createState() => _VirtualTryOnPageState();
}

class _VirtualTryOnPageState extends State<VirtualTryOnPage> {
  final ImagePicker picker = ImagePicker();

  XFile? personImage;
  Uint8List? personImageBytes;
  final List<XFile> garmentImages = [];
  List<Map<String, dynamic>> wardrobeItems = [];
  final Set<String> selectedWardrobeIds = <String>{};
  bool loadingWardrobe = true;

  bool consent = false;
  bool loading = false;
  String? resultImage;
  String? statusMessage;
  String? errorMessage;

  // Empty unless explicitly configured with a confirmed try-on endpoint.
  String get _confirmedEndpoint =>
      (widget.tryOnEndpoint ?? const String.fromEnvironment('TRY_ON_API_URL'))
          .trim();

  bool get _hasConfirmedEndpoint => _confirmedEndpoint.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _loadWardrobe();
  }

  Future<void> _loadWardrobe() async {
    try {
      final items = await LocalWardrobeStorage.loadWardrobe();
      if (!mounted) return;
      setState(() {
        wardrobeItems = items;
        loadingWardrobe = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => loadingWardrobe = false);
    }
  }

  Future<void> selectPersonImage() async {
    final image = await picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 85,
    );

    if (image != null) {
      final bytes = await image.readAsBytes();
      if (!mounted) return;
      setState(() {
        personImage = image;
        personImageBytes = bytes;
        resultImage = null;
        statusMessage = null;
        errorMessage = null;
      });
      AppFeedback.showSuccess(context, 'Personal photo ready for try-on.');
    }
  }

  Future<void> selectGarmentImages() async {
    final images = await picker.pickMultiImage(imageQuality: 85);

    if (images.isNotEmpty) {
      setState(() {
        garmentImages
          ..clear()
          ..addAll(images.take(5));
        resultImage = null;
        statusMessage = null;
        errorMessage = null;
      });
      if (mounted) {
        AppFeedback.showSuccess(
          context,
          'Added ${garmentImages.length} extra garment photo(s).',
        );
      }
    }
  }

  Future<String> imageToBase64(XFile image) async {
    final bytes = await image.readAsBytes();
    return 'data:image/jpeg;base64,${base64Encode(bytes)}';
  }

  int get _totalSelectedGarments =>
      selectedWardrobeIds.length + garmentImages.length;

  void _resetSelection() {
    setState(() {
      personImage = null;
      personImageBytes = null;
      garmentImages.clear();
      selectedWardrobeIds.clear();
      consent = false;
      resultImage = null;
      statusMessage = null;
      errorMessage = null;
    });
  }

  Future<void> generateOutfit() async {
    if (personImage == null || _totalSelectedGarments == 0) {
      setState(() {
        errorMessage =
            'Please upload your photo and select at least one clothing item from your wardrobe or gallery.';
      });
      return;
    }

    if (!consent) {
      setState(() {
        errorMessage = 'Please provide consent before continuing.';
      });
      return;
    }

    if (!_hasConfirmedEndpoint) {
      setState(() {
        statusMessage = null;
        resultImage = null;
        errorMessage =
            'Virtual Try-On backend endpoint is not yet available in the team API '
            '(${ApiConfig.baseUrl}). No simulated try-on image was generated.';
      });
      return;
    }

    setState(() {
      loading = true;
      errorMessage = null;
      statusMessage = null;
      resultImage = null;
    });

    final client = widget.httpClient ?? http.Client();
    final ownsClient = widget.httpClient == null;

    try {
      final personBase64 = await imageToBase64(personImage!);
      final clothesBase64 = <String>[];

      for (final item in wardrobeItems) {
        final id = item['id']?.toString() ?? '';
        if (!selectedWardrobeIds.contains(id)) continue;
        final b64 = item['imageBase64']?.toString() ?? '';
        if (b64.isNotEmpty) {
          clothesBase64.add('data:image/jpeg;base64,$b64');
        }
      }

      for (final image in garmentImages) {
        clothesBase64.add(await imageToBase64(image));
      }

      final response = await client
          .post(
            Uri.parse(_confirmedEndpoint),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'personImage': personBase64,
              'garmentImages': clothesBase64,
              'garmentIds': selectedWardrobeIds.toList(),
              'consent': true,
            }),
          )
          .timeout(const Duration(seconds: 15));

      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw Exception('Server returned ${response.statusCode}');
      }

      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final url = data['imageUrl']?.toString() ?? data['image_url']?.toString();

      if (data['success'] == true && url != null && url.isNotEmpty) {
        if (!mounted) return;
        setState(() {
          resultImage = url;
          statusMessage = 'Virtual try-on generated successfully.';
        });
        AppFeedback.showSuccess(context, 'Virtual try-on result is ready.');
      } else {
        throw Exception(data['message'] ?? 'Could not generate outfit.');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        errorMessage =
            'Virtual Try-On request could not be completed ($e). '
            'No fabricated preview was generated.';
      });
    } finally {
      if (ownsClient) {
        client.close();
      }
      if (mounted) {
        setState(() {
          loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    const forest = AppColors.forest;

    return Scaffold(
      backgroundColor: AppColors.cream,
      appBar: AppBar(
        title: const Text('Virtual Try-On'),
        actions: [
          if (personImage != null ||
              _totalSelectedGarments > 0 ||
              consent ||
              resultImage != null)
            IconButton(
              onPressed: loading ? null : _resetSelection,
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
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [forest, AppColors.forestDeep],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(22),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Icon(
                            Icons.accessibility_new_rounded,
                            color: AppColors.cream,
                            size: 24,
                          ),
                        ),
                        const SizedBox(width: 12),
                        const Expanded(
                          child: Text(
                            'Try Before You Wear',
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'Upload your photo and choose clothing from your wardrobe to request a try-on preview.',
                      style: TextStyle(color: Colors.white70, fontSize: 13),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              AppStatusBanner(
                kind: _hasConfirmedEndpoint
                    ? FeedbackKind.success
                    : FeedbackKind.info,
                message: _hasConfirmedEndpoint
                    ? 'Connected to configured Try-On endpoint.'
                    : 'Try-On backend endpoint is pending integration. You can stage your photo and wardrobe items; results will only appear once the backend service is active.',
              ),
              const SizedBox(height: 20),

              EditorialCard(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const AppSectionHeader(
                      title: '1. Upload Your Photo',
                      subtitle: 'Used only with your explicit consent',
                    ),
                    const SizedBox(height: 12),
                    if (personImageBytes != null) ...[
                      ClipRRect(
                        borderRadius: BorderRadius.circular(14),
                        child: Container(
                          color: AppColors.sand,
                          height: 200,
                          child: Image.memory(
                            personImageBytes!,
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
                      onPressed: loading ? null : selectPersonImage,
                      icon: const Icon(Icons.person_outline),
                      label: Text(
                        personImage == null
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
                      title: '2. Select Clothing From Your Wardrobe',
                      subtitle: '$_totalSelectedGarments item(s) selected',
                    ),
                    const SizedBox(height: 12),
                    if (loadingWardrobe)
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Center(
                          child: CircularProgressIndicator(color: forest),
                        ),
                      )
                    else if (wardrobeItems.isEmpty)
                      const AppEmptyState(
                        icon: Icons.checkroom_outlined,
                        title: 'No saved wardrobe items',
                        message:
                            'Add clothes in Wardrobe or pick garment photos below.',
                      )
                    else
                      Material(
                        color: AppColors.surfaceWarm,
                        borderRadius: BorderRadius.circular(14),
                        clipBehavior: Clip.antiAlias,
                        child: Container(
                          constraints: const BoxConstraints(maxHeight: 240),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: AppColors.border),
                          ),
                          child: ListView.separated(
                            shrinkWrap: true,
                            itemCount: wardrobeItems.length,
                            separatorBuilder: (_, _) => const Divider(),
                            itemBuilder: (context, index) {
                              final item = wardrobeItems[index];
                              final id = item['id']?.toString() ?? '';
                              final name = item['name']?.toString() ?? 'Item';
                              final category =
                                  item['category']?.toString() ?? '';
                              final imageBase64 =
                                  item['imageBase64']?.toString() ?? '';
                              final isSelected =
                                  selectedWardrobeIds.contains(id);

                              return Material(
                                color: Colors.transparent,
                                clipBehavior: Clip.antiAlias,
                                child: CheckboxListTile(
                                  value: isSelected,
                                  activeColor: forest,
                                  secondary: GarmentImage(
                                    itemId: id,
                                    imageBase64: imageBase64,
                                    imageUrl: item['imageUrl']?.toString() ??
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
                                      color: AppColors.ink,
                                    ),
                                  ),
                                  subtitle: Text(category),
                                  onChanged: loading || id.isEmpty
                                      ? null
                                      : (checked) {
                                          setState(() {
                                            if (checked == true) {
                                              selectedWardrobeIds.add(id);
                                            } else {
                                              selectedWardrobeIds.remove(id);
                                            }
                                            resultImage = null;
                                            statusMessage = null;
                                            errorMessage = null;
                                          });
                                        },
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: loading ? null : selectGarmentImages,
                      icon: const Icon(Icons.photo_library_outlined),
                      label: const Text('Or Pick Additional Clothing Photos'),
                    ),
                    if (garmentImages.isNotEmpty ||
                        selectedWardrobeIds.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Text(
                          'Selected: ${selectedWardrobeIds.length} wardrobe item(s), '
                          '${garmentImages.length} extra photo(s).',
                          style: const TextStyle(
                            color: forest,
                            fontWeight: FontWeight.w600,
                            fontSize: 12.5,
                          ),
                        ),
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
                child: Material(
                  color: Colors.transparent,
                  clipBehavior: Clip.antiAlias,
                  child: CheckboxListTile(
                    value: consent,
                    activeColor: forest,
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'I consent to processing my uploaded photo for virtual try-on.',
                      style:
                          TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500),
                    ),
                    onChanged: loading
                        ? null
                        : (value) {
                            setState(() {
                              consent = value ?? false;
                            });
                          },
                  ),
                ),
              ),
              const SizedBox(height: 18),

              ElevatedButton.icon(
                onPressed: loading ? null : generateOutfit,
                icon: const Icon(Icons.auto_awesome),
                label:
                    Text(loading ? 'Generating...' : 'Request Virtual Try-On'),
              ),

              if (loading) ...[
                const SizedBox(height: 20),
                const AppLoadingState(
                  message: 'Processing your try-on request...',
                ),
              ],

              if (statusMessage != null) ...[
                const SizedBox(height: 16),
                AppStatusBanner(
                  kind: FeedbackKind.success,
                  message: statusMessage!,
                ),
              ],

              if (errorMessage != null) ...[
                const SizedBox(height: 16),
                AppStatusBanner(
                  kind: FeedbackKind.error,
                  message: errorMessage!,
                ),
              ],

              if (resultImage != null) ...[
                const SizedBox(height: 24),
                EditorialCard(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const AppSectionHeader(title: 'Your Virtual Try-On Result'),
                      const SizedBox(height: 12),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(14),
                        child: _buildResultImage(resultImage!),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildResultImage(String source) {
    if (source.startsWith('data:image')) {
      try {
        final rawBase64 = source.split(',').last;
        return Image.memory(
          base64Decode(rawBase64),
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) =>
              const Text('Could not load the generated image.'),
        );
      } catch (_) {
        return const Text('Could not load the generated image.');
      }
    }

    return Image.network(
      source,
      fit: BoxFit.contain,
      errorBuilder: (_, _, _) =>
          const Text('Could not load the generated image.'),
    );
  }
}
