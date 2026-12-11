import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:http/http.dart' as http;

class VirtualTryOnPage extends StatefulWidget {
  const VirtualTryOnPage({super.key});

  @override
  State<VirtualTryOnPage> createState() => _VirtualTryOnPageState();
}

class _VirtualTryOnPageState extends State<VirtualTryOnPage> {
  final ImagePicker picker = ImagePicker();

  XFile? personImage;
  final List<XFile> garmentImages = [];

  bool consent = false;
  bool loading = false;
  String? resultImage;
  String? errorMessage;

  // Replace this with the API URL provided by your backend team.
  final String apiUrl = 'http://localhost:3000/api/try-on';

  Future<void> selectPersonImage() async {
    final image = await picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 85,
    );

    if (image != null) {
      setState(() {
        personImage = image;
        resultImage = null;
        errorMessage = null;
      });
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
        errorMessage = null;
      });
    }
  }

  Future<String> imageToBase64(XFile image) async {
    final bytes = await image.readAsBytes();
    return 'data:image/jpeg;base64,${base64Encode(bytes)}';
  }

  Future<void> generateOutfit() async {
    if (personImage == null || garmentImages.isEmpty) {
      setState(() {
        errorMessage =
            'Please upload your photo and at least one clothing image.';
      });
      return;
    }

    if (!consent) {
      setState(() {
        errorMessage = 'Please provide consent before continuing.';
      });
      return;
    }

    setState(() {
      loading = true;
      errorMessage = null;
      resultImage = null;
    });

    try {
      final personBase64 = await imageToBase64(personImage!);

      final List<String> clothesBase64 = [];

      for (final image in garmentImages) {
        clothesBase64.add(await imageToBase64(image));
      }

      final response = await http.post(
        Uri.parse(apiUrl),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'personImage': personBase64,
          'garmentImages': clothesBase64,
          'consent': true,
        }),
      );

      if (response.statusCode != 200) {
        throw Exception('Server error: ${response.statusCode}');
      }

      final data = jsonDecode(response.body);

      if (data['success'] == true && data['imageUrl'] != null) {
        setState(() {
          resultImage = data['imageUrl'];
        });
      } else {
        throw Exception(data['message'] ?? 'Could not generate outfit.');
      }
    } catch (e) {
      setState(() {
        errorMessage = 'Try-on failed: $e';
      });
    } finally {
      if (mounted) {
        setState(() {
          loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    const forest = Color(0xFF315C45);

    return Scaffold(
      appBar: AppBar(
        title: const Text('AI Virtual Try-On'),
        backgroundColor: forest,
        foregroundColor: Colors.white,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Try Before You Wear',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            const Text(
              'Upload your photo and clothing images to preview an outfit.',
            ),
            const SizedBox(height: 24),

            const Text(
              '1. Upload Your Photo',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 10),

            OutlinedButton.icon(
              onPressed: loading ? null : selectPersonImage,
              icon: const Icon(Icons.person),
              label: Text(
                personImage == null ? 'Choose Your Photo' : 'Change Your Photo',
              ),
            ),

            if (personImage != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Image.network(
                  personImage!.path,
                  height: 180,
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) =>
                      const Text('Photo selected successfully.'),
                ),
              ),

            const SizedBox(height: 28),

            const Text(
              '2. Upload Clothing Images',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 10),

            OutlinedButton.icon(
              onPressed: loading ? null : selectGarmentImages,
              icon: const Icon(Icons.checkroom),
              label: const Text('Choose Clothing Photos'),
            ),

            if (garmentImages.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  '${garmentImages.length} clothing image(s) selected.',
                ),
              ),

            const SizedBox(height: 24),

            CheckboxListTile(
              value: consent,
              activeColor: forest,
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'I consent to processing my uploaded photo for virtual try-on.',
              ),
              onChanged: loading
                  ? null
                  : (value) {
                      setState(() {
                        consent = value ?? false;
                      });
                    },
            ),

            const SizedBox(height: 16),

            ElevatedButton.icon(
              onPressed: loading ? null : generateOutfit,
              icon: const Icon(Icons.auto_awesome),
              label: Text(loading ? 'Generating...' : 'Generate My Outfit'),
              style: ElevatedButton.styleFrom(
                backgroundColor: forest,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.all(16),
              ),
            ),

            if (loading) ...[
              const SizedBox(height: 20),
              const Center(child: CircularProgressIndicator()),
              const Center(child: Text('Creating your virtual outfit...')),
            ],

            if (errorMessage != null) ...[
              const SizedBox(height: 16),
              Text(errorMessage!, style: const TextStyle(color: Colors.red)),
            ],

            if (resultImage != null) ...[
              const SizedBox(height: 28),
              const Text(
                'Your Virtual Try-On Result',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              Image.network(
                resultImage!,
                fit: BoxFit.contain,
                errorBuilder: (_, __, ___) =>
                    const Text('Could not load the generated image.'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
