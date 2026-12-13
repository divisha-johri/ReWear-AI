import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../theme/app_colors.dart';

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
    builder: (sheetContext) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  'Select Photo Source',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                    color: AppColors.forest,
                  ),
                ),
              ),
              Material(
                color: Colors.transparent,
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  leading: const Icon(
                    Icons.camera_alt_outlined,
                    color: AppColors.forest,
                  ),
                  title: const Text('Take Photo'),
                  onTap: () => Navigator.pop(sheetContext, ImageSource.camera),
                ),
              ),
              Material(
                color: Colors.transparent,
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  leading: const Icon(
                    Icons.photo_library_outlined,
                    color: AppColors.forest,
                  ),
                  title: const Text('Choose from Gallery'),
                  onTap: () => Navigator.pop(sheetContext, ImageSource.gallery),
                ),
              ),
            ],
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
