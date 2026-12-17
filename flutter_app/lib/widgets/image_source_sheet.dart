import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../theme/app_colors.dart';

/// Backend enforces `MAX_IMAGE_UPLOAD_BYTES = 5 * 1024 * 1024`.
const int maxUploadImageBytes = 5 * 1024 * 1024;

/// Prompts the user to pick an image from Camera or Gallery and returns base64.
Future<String?> pickGarmentImageBase64(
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
              ListTile(
                leading: const Icon(
                  Icons.camera_alt_outlined,
                  color: AppColors.forest,
                ),
                title: const Text('Take Photo'),
                onTap: () => Navigator.pop(sheetContext, ImageSource.camera),
              ),
              ListTile(
                leading: const Icon(
                  Icons.photo_library_outlined,
                  color: AppColors.forest,
                ),
                title: const Text('Choose from Gallery'),
                onTap: () => Navigator.pop(sheetContext, ImageSource.gallery),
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

    return base64Encode(bytes);
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not select image: $e')),
      );
    }
    return null;
  }
}
