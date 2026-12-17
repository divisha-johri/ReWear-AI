import 'dart:convert';
import 'dart:typed_data';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../theme/app_colors.dart';
import 'rewear_components.dart';

/// Backend enforces `MAX_IMAGE_UPLOAD_BYTES = 5 * 1024 * 1024`.
const int maxUploadImageBytes = 5 * 1024 * 1024;

/// Selected garment image payload with raw bytes, filename, and base64 preview.
class PickedGarmentImage {
  final Uint8List bytes;
  final String filename;

  const PickedGarmentImage({
    required this.bytes,
    required this.filename,
  });

  String get base64 => base64Encode(bytes);
}

/// Prompts the user to pick an image from Camera or Gallery and returns raw bytes.
Future<PickedGarmentImage?> pickGarmentImage(
  BuildContext context,
  ImagePicker picker, {
  ImageSource? source,
}) async {
  ImageSource? chosenSource = source;

  chosenSource ??= await showModalBottomSheet<ImageSource>(
    context: context,
    backgroundColor: AppColors.cream,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
    ),
    builder: (sheetContext) {
      return SafeSplashScope(
        child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.border,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Select Photo Source',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: AppColors.forestDeep,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Use clear natural lighting for best wardrobe previews.',
                style: TextStyle(color: AppColors.mutedText, fontSize: 12.5),
              ),
              const SizedBox(height: 14),
              Material(
                color: AppColors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: const BorderSide(color: AppColors.border),
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    ListTile(
                      leading: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: AppColors.sageSoft,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(
                          Icons.camera_alt_outlined,
                          color: AppColors.forest,
                          size: 20,
                        ),
                      ),
                      title: const Text(
                        'Take Photo',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: AppColors.charcoal,
                        ),
                      ),
                      trailing: const Icon(
                        Icons.chevron_right,
                        color: AppColors.mutedText,
                      ),
                      onTap: () => Navigator.pop(sheetContext, ImageSource.camera),
                    ),
                    const Divider(),
                    ListTile(
                      leading: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: AppColors.sageSoft,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(
                          Icons.photo_library_outlined,
                          color: AppColors.forest,
                          size: 20,
                        ),
                      ),
                      title: const Text(
                        'Choose from Gallery',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: AppColors.charcoal,
                        ),
                      ),
                      trailing: const Icon(
                        Icons.chevron_right,
                        color: AppColors.mutedText,
                      ),
                      onTap: () => Navigator.pop(sheetContext, ImageSource.gallery),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      );
    },
  );

  if (chosenSource == null) return null;

  try {
    final image = await picker.pickImage(
      source: chosenSource,
      imageQuality: 75,
      maxWidth: 1200,
    );

    if (image == null) return null;

    final bytes = await image.readAsBytes();
    if (bytes.length > maxUploadImageBytes) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Image exceeds 5 MB limit. Choose a smaller photo.'),
          ),
        );
      }
      return null;
    }

    final name = image.name.trim().isNotEmpty ? image.name.trim() : 'garment.jpg';
    return PickedGarmentImage(bytes: bytes, filename: name);
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not select image: $e')),
      );
    }
    return null;
  }
}

/// Prompts the user to pick an image from Camera or Gallery and returns base64.
Future<String?> pickGarmentImageBase64(
  BuildContext context,
  ImagePicker picker, {
  ImageSource? source,
}) async {
  final picked = await pickGarmentImage(context, picker, source: source);
  return picked?.base64;
}
