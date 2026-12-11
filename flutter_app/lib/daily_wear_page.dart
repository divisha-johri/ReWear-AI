
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

const Color _forest = Color(0xFF244C3A);
const Color _cream = Color(0xFFFFF7EA);
const Color _lightGreen = Color(0xFFE7EFE8);

class DailyWearPage extends StatefulWidget {
  const DailyWearPage({super.key});

  @override
  State<DailyWearPage> createState() => _DailyWearPageState();
}

class _DailyWearPageState extends State<DailyWearPage> {
  List<Map<String, dynamic>> _clothes = [];

  final Set<String> _loggingIds = <String>{};
  final Set<String> _wornToday = <String>{};

  bool _isLoading = true;
  String? _error;

  // Date-specific daily storage key.
  String get _todayStorageKey {
    final now = DateTime.now();

    final date =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

    return 'worn_items_$date';
  }

  @override
  void initState() {
    super.initState();
    _loadWardrobeAndTodayLog();
  }

  // Load the same wardrobe saved by main.dart.
  Future<void> _loadWardrobeAndTodayLog() async {
    try {
      final prefs = await SharedPreferences.getInstance();

      final savedWardrobe = prefs.getString('wardrobe_clothes');

      final decoded = savedWardrobe == null
          ? <dynamic>[]
          : jsonDecode(savedWardrobe) as List<dynamic>;

      final items = decoded
          .map((value) => Map<String, dynamic>.from(value as Map))
          .toList();

      // Assign permanent IDs to older wardrobe entries.
      var wardrobeChanged = false;

      for (var index = 0; index < items.length; index++) {
        final existingId = items[index]['id']?.toString();

        if (existingId == null || existingId.isEmpty) {
          items[index]['id'] =
              'wardrobe_${DateTime.now().microsecondsSinceEpoch}_$index';

          wardrobeChanged = true;
        }
      }

      if (wardrobeChanged) {
        await prefs.setString(
          'wardrobe_clothes',
          jsonEncode(items),
        );
      }

      // Load today's wear records.
      final savedToday =
          prefs.getStringList(_todayStorageKey) ?? <String>[];

      if (!mounted) return;

      setState(() {
        _clothes = items;

        _wornToday
          ..clear()
          ..addAll(savedToday);

        _isLoading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;

      setState(() {
        _error = 'Could not load your saved wardrobe: $error';
        _isLoading = false;
      });
    }
  }

  // Mark a clothing item as worn.
  Future<void> _markAsWorn(
    Map<String, dynamic> item,
  ) async {
    final itemId = item['id']?.toString() ?? '';

    if (itemId.isEmpty ||
        _wornToday.contains(itemId) ||
        _loggingIds.contains(itemId)) {
      return;
    }

    setState(() {
      _loggingIds.add(itemId);
    });

    try {
      final prefs = await SharedPreferences.getInstance();

      // Read the latest wardrobe before updating it.
      final savedWardrobe =
          prefs.getString('wardrobe_clothes');

      final decoded = savedWardrobe == null
          ? <dynamic>[]
          : jsonDecode(savedWardrobe) as List<dynamic>;

      final latestItems = decoded
          .map((value) => Map<String, dynamic>.from(value as Map))
          .toList();

      final itemIndex = latestItems.indexWhere(
        (clothing) => clothing['id']?.toString() == itemId,
      );

      if (itemIndex == -1) {
        throw Exception(
          'This clothing item is no longer in your wardrobe.',
        );
      }

      final currentCount =
          (latestItems[itemIndex]['wearCount'] as num?)?.toInt() ?? 0;

      final newCount = currentCount + 1;

      latestItems[itemIndex]['wearCount'] = newCount;

      // Save today's log.
      final savedToday =
          prefs.getStringList(_todayStorageKey) ?? <String>[];

      if (!savedToday.contains(itemId)) {
        savedToday.add(itemId);
      }

      // Save updated wardrobe and daily log.
      await prefs.setString(
        'wardrobe_clothes',
        jsonEncode(latestItems),
      );

      await prefs.setStringList(
        _todayStorageKey,
        savedToday,
      );

      await prefs.setInt(
        'wear_count_$itemId',
        newCount,
      );

      if (!mounted) return;

      setState(() {
        _clothes = latestItems;
        _wornToday.add(itemId);
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${item['name'] ?? 'Item'} marked as worn!',
          ),
          backgroundColor: _forest,
        ),
      );
    } catch (error) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not log wear: $error'),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _loggingIds.remove(itemId);
        });
      }
    }
  }

  // Retry loading wardrobe.
  Future<void> _retry() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });

    await _loadWardrobeAndTodayLog();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _cream,
      appBar: AppBar(
        title: const Text(
          'Daily Wear Log',
          style: TextStyle(
            color: _forest,
            fontWeight: FontWeight.bold,
          ),
        ),
        backgroundColor: _cream,
        foregroundColor: _forest,
        elevation: 0,
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return const Center(
        child: CircularProgressIndicator(
          color: _forest,
        ),
      );
    }

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(
                Icons.error_outline,
                size: 45,
                color: Colors.red,
              ),
              const SizedBox(height: 12),
              const Text('Unable to load wardrobe'),
              const SizedBox(height: 8),
              Text(
                _error!,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: _retry,
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    if (_clothes.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Your wardrobe is empty. Add clothes in the Wardrobe tab first.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(18),
      children: [
        // Daily wear summary.
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: _forest,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(
                Icons.eco,
                color: Colors.white,
                size: 30,
              ),
              const SizedBox(height: 10),
              const Text(
                'What did you wear today?',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Select the clothes you wore today and track your sustainable fashion journey.',
                style: TextStyle(
                  color: Colors.white70,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                '${_wornToday.length} items logged today',
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 22),

        const Text(
          'Your Wardrobe',
          style: TextStyle(
            fontSize: 19,
            fontWeight: FontWeight.bold,
            color: _forest,
          ),
        ),

        const SizedBox(height: 12),

        ..._clothes.map(_buildClothingTile),

        const SizedBox(height: 20),

        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: _lightGreen,
            borderRadius: BorderRadius.circular(15),
          ),
          child: const Text(
            'Tip: Rewearing your existing clothes helps reduce unnecessary fashion consumption.',
            style: TextStyle(
              color: _forest,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }

  // Individual clothing card.
  Widget _buildClothingTile(
    Map<String, dynamic> item,
  ) {
    final itemId = item['id']?.toString() ?? '';

    final isWorn = _wornToday.contains(itemId);
    final isLogging = _loggingIds.contains(itemId);

    final imageBase64 =
        item['imageBase64']?.toString() ?? '';

    final wearCount =
        (item['wearCount'] as num?)?.toInt() ?? 0;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: Colors.white,
      child: ListTile(
        contentPadding: const EdgeInsets.all(12),

        leading: _buildItemImage(imageBase64),

        title: Text(
          item['name']?.toString() ?? 'Unnamed item',
          style: const TextStyle(
            fontWeight: FontWeight.bold,
          ),
        ),

        subtitle: Text(
          '${item['category'] ?? 'Uncategorised'} • Worn $wearCount times',
        ),

        trailing: isLogging
            ? const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                ),
              )
            : ElevatedButton(
                onPressed: isWorn
                    ? null
                    : () => _markAsWorn(item),

                style: ElevatedButton.styleFrom(
                  backgroundColor: _forest,
                  foregroundColor: Colors.white,
                  disabledBackgroundColor:
                      Colors.green.shade100,
                  disabledForegroundColor: _forest,
                ),

                child: Text(
                  isWorn ? 'Logged ✓' : 'Mark Worn',
                ),
              ),
      ),
    );
  }

  // Display uploaded clothing image.
  Widget _buildItemImage(String imageBase64) {
    if (imageBase64.isEmpty) {
      return const CircleAvatar(
        backgroundColor: _lightGreen,
        child: Icon(
          Icons.checkroom,
          color: _forest,
        ),
      );
    }

    try {
      return ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Image.memory(
          base64Decode(imageBase64),
          width: 55,
          height: 55,
          fit: BoxFit.cover,
          errorBuilder: (context, error, stackTrace) {
            return const SizedBox(
              width: 55,
              height: 55,
              child: Icon(
                Icons.checkroom,
                color: _forest,
              ),
            );
          },
        ),
      );
    } catch (_) {
      return const CircleAvatar(
        backgroundColor: _lightGreen,
        child: Icon(
          Icons.checkroom,
          color: _forest,
        ),
      );
    }
  }
}
