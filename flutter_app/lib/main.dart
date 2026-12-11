import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'virtual_try_on_page.dart';
import 'services/api_client.dart';
import 'models/purchase_check_result.dart';
import 'daily_wear_page.dart';
import 'sustainability_dashboard_page.dart';

const Color forest = Color(0xFF244C3A);
const Color cream = Color(0xFFFFF7EA);
const Color beige = Color(0xFFE9DFCF);
const Color lightGreen = Color(0xFFE7EFE8);

const List<String> clothingCategories = [
  'Tops',
  'Bottoms',
  'Dresses',
  'Outerwear',
  'Shoes',
  'Accessories',
];

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ReWearApp());
}

class ReWearApp extends StatelessWidget {
  const ReWearApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'ReWear AI',
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: cream,
        colorScheme: ColorScheme.fromSeed(
          seedColor: forest,
          primary: forest,
          surface: cream,
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: cream,
          foregroundColor: forest,
          elevation: 0,
        ),
      ),
      home: const MainScreen(),
    );
  }
}

// --------------------------------------------------
// MAIN SCREEN AND LOCAL STORAGE
// --------------------------------------------------

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  int selectedIndex = 0;
  bool isLoading = true;

  List<Map<String, dynamic>> clothes = [];
  int reusedItems = 0;

  @override
  void initState() {
    super.initState();
    loadWardrobe();
  }

  Future<void> loadWardrobe() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedClothes = prefs.getString('wardrobe_clothes');

      if (savedClothes != null) {
        final List decoded = jsonDecode(savedClothes);
        clothes = decoded
            .map((item) => Map<String, dynamic>.from(item))
            .toList();

        var addedIds = false;
        for (var index = 0; index < clothes.length; index++) {
          final id = clothes[index]['id']?.toString();
          if (id == null || id.isEmpty) {
            clothes[index]['id'] =
                'wardrobe_${DateTime.now().microsecondsSinceEpoch}_$index';
            addedIds = true;
          }
        }
        if (addedIds) {
          await prefs.setString('wardrobe_clothes', jsonEncode(clothes));
        }
      }

      reusedItems = prefs.getInt('reused_items') ?? 0;
    } catch (e) {
      debugPrint('Error loading wardrobe: $e');
    }

    if (mounted) {
      setState(() => isLoading = false);
    }
  }

  Future<void> saveWardrobe() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('wardrobe_clothes', jsonEncode(clothes));
    await prefs.setInt('reused_items', reusedItems);
  }

  Future<void> addClothing(Map<String, dynamic> item) async {
    final newItem = Map<String, dynamic>.from(item);
    newItem['id'] ??=
        'wardrobe_${DateTime.now().microsecondsSinceEpoch}_${clothes.length}';
    setState(() => clothes.add(newItem));
    await saveWardrobe();
  }

  Future<void> deleteClothing(int index) async {
    setState(() => clothes.removeAt(index));
    await saveWardrobe();
  }
Future<void> updateClothing(
  int index,
  Map<String, dynamic> updatedItem,
) async {
  if (index < 0 || index >= clothes.length) return;

  setState(() {
    clothes[index] = {
      ...clothes[index],
      ...updatedItem,
    };
  });

  await saveWardrobe();
}
 
Future<void> logWear(int index) async {
  if (index < 0 || index >= clothes.length) return;

  final prefs = await SharedPreferences.getInstance();

  final now = DateTime.now();
  final date =
      '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

  final dailyKey = 'worn_items_$date';
  final dailyIds = prefs.getStringList(dailyKey) ?? [];

  final id = clothes[index]['id']?.toString();

  if (id == null || id.isEmpty) return;

  // Prevent duplicate logging on the same day.
  if (dailyIds.contains(id)) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('This item is already logged today!'),
      ),
    );
    return;
  }

  setState(() {
    final current =
        (clothes[index]['wearCount'] as num?)?.toInt() ?? 0;

    clothes[index]['wearCount'] = current + 1;
    reusedItems++;
    dailyIds.add(id);
  });

  await prefs.setStringList(dailyKey, dailyIds);
  await saveWardrobe();
}





  double get totalCostPerWear {
    double totalCost = 0;
    int totalWears = 0;

    for (final item in clothes) {
      totalCost += (item['price'] as num?)?.toDouble() ?? 0;
      totalWears += (item['wearCount'] as int?) ?? 0;
    }

    if (totalWears == 0) return 0;
    return totalCost / totalWears;
  }

  void changePage(int index) {
    setState(() => selectedIndex = index);
  }
  Future<void> markOutfitReused(List<String> itemIds) async {
  final prefs = await SharedPreferences.getInstance();

  final now = DateTime.now();
  final dateKey =
      'worn_items_${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

  final wornToday = prefs.getStringList(dateKey) ?? [];

  int newlyWorn = 0;

  for (final id in itemIds) {
    if (wornToday.contains(id)) continue;

    final index = clothes.indexWhere(
      (item) => item['id']?.toString() == id,
    );

    if (index == -1) continue;

    final currentCount =
        (clothes[index]['wearCount'] as num?)?.toInt() ?? 0;

    clothes[index] = {
      ...clothes[index],
      'wearCount': currentCount + 1,
    };

    wornToday.add(id);
    newlyWorn++;
  }

  if (newlyWorn == 0) return;

  reusedItems += newlyWorn;

  await prefs.setStringList(dateKey, wornToday);
  await saveWardrobe();

  if (mounted) {
    setState(() {});
  }
}

  @override
  Widget build(BuildContext context) {
    final pages = [
      HomePage(
        clothes: clothes,
        reusedItems: reusedItems,
        averageCostPerWear: totalCostPerWear,
        onManageWardrobe: () => changePage(1),
        onDiscover: () => changePage(2),
        onRefreshWardrobe: loadWardrobe,
      ),
      WardrobePage(
        clothes: clothes,
        onAdd: addClothing,
        onDelete: deleteClothing,
        onUpdate: updateClothing,
        onLogWear: logWear,
      ),
      DiscoverPage(
  clothes: clothes,
  onReused: markOutfitReused,
),
      ProfilePage(
        totalClothes: clothes.length,
        reusedItems: reusedItems,
        averageCostPerWear: totalCostPerWear,
      ),
    ];

    return Scaffold(
      body: SafeArea(
        child: isLoading
            ? const Center(child: CircularProgressIndicator(color: forest))
            : IndexedStack(index: selectedIndex, children: pages),
      ),
      bottomNavigationBar: NavigationBar(
        backgroundColor: cream,
        indicatorColor: beige,
        selectedIndex: selectedIndex,
        onDestinationSelected: changePage,
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home),
            label: 'Home',
          ),
          NavigationDestination(
            icon: Icon(Icons.checkroom_outlined),
            selectedIcon: Icon(Icons.checkroom),
            label: 'Wardrobe',
          ),
          NavigationDestination(
            icon: Icon(Icons.auto_awesome_outlined),
            selectedIcon: Icon(Icons.auto_awesome),
            label: 'Discover',
          ),
          NavigationDestination(
            icon: Icon(Icons.person_outline),
            selectedIcon: Icon(Icons.person),
            label: 'Profile',
          ),
        ],
      ),
    );
  }
}

// --------------------------------------------------
// HOME PAGE
// --------------------------------------------------

class HomePage extends StatefulWidget {
  final List<Map<String, dynamic>> clothes;
  final int reusedItems;
  final double averageCostPerWear;
  final VoidCallback onManageWardrobe;
  final VoidCallback onDiscover;
  final Future<void> Function() onRefreshWardrobe;

  const HomePage({
    super.key,
    required this.clothes,
    required this.reusedItems,
    required this.averageCostPerWear,
    required this.onManageWardrobe,
    required this.onDiscover,
    required this.onRefreshWardrobe,
  });

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  List<String> _todayWearIds = [];
  bool _loadingToday = true;

  String get _todayKey {
    final now = DateTime.now();
    final date = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    return 'worn_items_$date';
  }

  @override
  void initState() {
    super.initState();
    _loadTodayWearLog();
  }

  Future<void> _loadTodayWearLog() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final ids = prefs.getStringList(_todayKey) ?? <String>[];
      if (!mounted) return;
      setState(() {
        _todayWearIds = ids;
        _loadingToday = false;
      });
    } catch (e) {
      debugPrint('Could not load today\'s wear log: $e');
      if (!mounted) return;
      setState(() => _loadingToday = false);
    }
  }

  Future<void> _openDailyWearPage() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => const DailyWearPage(),
      ),
    );
    await widget.onRefreshWardrobe();
    await _loadTodayWearLog();
  }

  @override
  Widget build(BuildContext context) {
    final clothes = widget.clothes;
    final totalWears = clothes.fold<int>(
      0,
      (sum, item) => sum + ((item['wearCount'] as int?) ?? 0),
    );
    final uniqueItemsReusedToday = _todayWearIds.toSet().length;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'REWEAR',
                    style: TextStyle(
                      color: forest,
                      fontWeight: FontWeight.bold,
                      fontSize: 23,
                      letterSpacing: 2,
                    ),
                  ),
                  Text(
                    'STYLE MEETS SUSTAINABILITY',
                    style: TextStyle(
                      color: Colors.grey,
                      fontSize: 9,
                      letterSpacing: 1,
                    ),
                  ),
                ],
              ),
              const Icon(
                Icons.account_circle_outlined,
                color: forest,
                size: 30,
              ),
            ],
          ),
          const SizedBox(height: 35),

          // DAILY SUSTAINABILITY DASHBOARD
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: lightGreen,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.eco, color: forest, size: 25),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Your Sustainability Impact',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: forest,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                const Text(
                  'Small choices today create a greener tomorrow.',
                  style: TextStyle(color: Colors.black54),
                ),
                const SizedBox(height: 18),
                if (_loadingToday)
                  const Center(
                    child: Padding(
                      padding: EdgeInsets.all(12),
                      child: CircularProgressIndicator(color: forest),
                    ),
                  )
                else
                  Row(
                    children: [
                      Expanded(
                        child: _impactCard(
                          Icons.recycling,
                          uniqueItemsReusedToday.toString(),
                          'Items Reused Today',
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _impactCard(
                          Icons.checkroom,
                          _todayWearIds.length.toString(),
                          'Wear Logs Today',
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _impactCard(
                          Icons.eco,
                          '—',
                          'CO₂ Saved',
                        ),
                      ),
                    ],
                  ),
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: _openDailyWearPage,
                    icon: const Icon(Icons.checkroom),
                    label: const Text('Log Today\'s Wear'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: forest,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.all(16),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Wear what you own before buying something new.',
                  style: TextStyle(
                    color: forest,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 25),
          const Text(
            'Hello, Fashion Lover 👋',
            style: TextStyle(color: Colors.grey),
          ),
          const SizedBox(height: 8),
          const Text(
            'Your wardrobe,\nreimagined.',
            style: TextStyle(
              fontSize: 30,
              fontWeight: FontWeight.w600,
              color: forest,
              height: 1.2,
            ),
          ),
          const SizedBox(height: 25),

          // OUTFIT DISCOVERY ENTRY POINT
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(22),
            decoration: BoxDecoration(
              color: forest,
              borderRadius: BorderRadius.circular(22),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.auto_awesome, color: beige),
                    SizedBox(width: 8),
                    Text(
                      'STYLE ASSISTANT',
                      style: TextStyle(
                        color: beige,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 1,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                const Text(
                  'Discover new looks from your own closet.',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 20),
                ElevatedButton(
                  onPressed: widget.onDiscover,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: beige,
                    foregroundColor: forest,
                  ),
                  child: const Text('Explore outfits →'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 30),
          const Text(
            'Your wardrobe at a glance',
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: forest,
            ),
          ),
          const SizedBox(height: 15),
          Row(
            children: [
              Expanded(
                child: _statCard(
                  Icons.checkroom,
                  clothes.length.toString(),
                  'Clothing Items',
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _statCard(
                  Icons.recycling,
                  widget.reusedItems.toString(),
                  'Wear Logs',
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _statCard(
                  Icons.repeat,
                  totalWears.toString(),
                  'Total Wears',
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _statCard(
                  Icons.currency_rupee,
                  '₹${widget.averageCostPerWear.toStringAsFixed(0)}',
                  'Average CPW',
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          const Text(
            'Cost per wear is based on recorded purchase prices and wear counts.',
            style: TextStyle(color: Colors.grey, fontSize: 11),
          ),
          const SizedBox(height: 25),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: widget.onManageWardrobe,
              icon: const Icon(Icons.add),
              label: const Text('Manage My Wardrobe'),
              style: OutlinedButton.styleFrom(
                foregroundColor: forest,
                side: const BorderSide(color: forest),
                padding: const EdgeInsets.all(15),
              ),
            ),
          ),
          const SizedBox(height: 25),
          if (clothes.isNotEmpty) ...[
            const Text(
              'Recently added',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: forest,
              ),
            ),
            const SizedBox(height: 12),
            ...clothes.reversed.take(3).map(
              (item) => ListTile(
                leading: const Icon(Icons.checkroom, color: forest),
                title: Text(item['name']?.toString() ?? ''),
                subtitle: Text(item['category']?.toString() ?? ''),
              ),
            ),
          ],
        ],
      ),
    );
  }

  static Widget _statCard(IconData icon, String value, String label) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: forest, size: 25),
          const SizedBox(height: 12),
          Text(
            value,
            style: const TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.bold,
              color: forest,
            ),
          ),
          Text(label, style: const TextStyle(color: Colors.grey, fontSize: 12)),
        ],
      ),
    );
  }
}

// --------------------------------------------------
// WARDROBE PAGE
// --------------------------------------------------


class WardrobePage extends StatefulWidget {
  final List<Map<String, dynamic>> clothes;
 final Future<void> Function(Map<String, dynamic>) onAdd;
final Future<void> Function(int) onDelete;
final Future<void> Function(int, Map<String, dynamic>) onUpdate;
final Future<void> Function(int) onLogWear;

  const WardrobePage({
  super.key,
  required this.clothes,
  required this.onAdd,
  required this.onDelete,
  required this.onUpdate, // ADD THIS LINE
  required this.onLogWear,
});

  @override
  State<WardrobePage> createState() => _WardrobePageState();
}

class _WardrobePageState extends State<WardrobePage> {
  String selectedFilter = 'All';

  final ImagePicker _picker = ImagePicker();

  Future<String?> _pickImage() async {
    try {
      final image = await _picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 70,
        maxWidth: 1200,
      );

      if (image == null) return null;

      return base64Encode(await image.readAsBytes());
    } catch (e) {
      if (!mounted) return null;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not select image: $e')),
      );

      return null;
    }
  }

  Future<void> showAddSheet() async {
    final nameController = TextEditingController();
    final priceController = TextEditingController();

    String selectedCategory = clothingCategories.first;
    String imageBase64 = '';
    bool isPickingImage = false;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: cream,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            Future<void> pickImage() async {
              setSheetState(() => isPickingImage = true);

              final image = await _pickImage();

              if (image != null) {
                setSheetState(() => imageBase64 = image);
              }

              setSheetState(() => isPickingImage = false);
            }

            return Padding(
              padding: EdgeInsets.only(
                left: 20,
                right: 20,
                top: 20,
                bottom: MediaQuery.of(context).viewInsets.bottom + 20,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Add to Your Wardrobe',
                      style: TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.bold,
                        color: forest,
                      ),
                    ),
                    const SizedBox(height: 18),
                    GestureDetector(
                      onTap: isPickingImage ? null : pickImage,
                      child: _imagePreview(imageBase64),
                    ),
                    const SizedBox(height: 15),
                    TextField(
                      controller: nameController,
                      decoration: const InputDecoration(
                        labelText: 'Clothing name',
                        hintText: 'e.g. White Shirt',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: priceController,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Purchase price (₹)',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      value: selectedCategory,
                      decoration: const InputDecoration(
                        labelText: 'Category',
                        border: OutlineInputBorder(),
                      ),
                      items: clothingCategories.map((category) {
                        return DropdownMenuItem(
                          value: category,
                          child: Text(category),
                        );
                      }).toList(),
                      onChanged: (value) {
                        if (value != null) {
                          setSheetState(() {
                            selectedCategory = value;
                          });
                        }
                      },
                    ),
                    const SizedBox(height: 18),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed: () async {
                          final name = nameController.text.trim();
                          final price = double.tryParse(
                                priceController.text.trim(),
                              ) ??
                              0;

                          if (name.isEmpty || price < 0) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Enter a valid name and price.',
                                ),
                              ),
                            );
                            return;
                          }

                          final item = <String, dynamic>{
                            'name': name,
                            'category': selectedCategory,
                            'price': price,
                            'wearCount': 0,
                            'imageBase64': imageBase64,
                            'dominantHexCode': '#E9DFCF',
                            'isUncertain': false,
                          };

                          Navigator.pop(sheetContext);
                          await widget.onAdd(item);
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: forest,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.all(15),
                        ),
                        child: const Text('Save Clothing Item'),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );

    nameController.dispose();
    priceController.dispose();
  }

  Future<void> _editClothing(int index) async {
    if (index < 0 || index >= widget.clothes.length) return;

    final original = Map<String, dynamic>.from(
      widget.clothes[index],
    );

    final nameController = TextEditingController(
      text: original['name']?.toString() ?? '',
    );

    final priceController = TextEditingController(
      text: (original['price'] ?? 0).toString(),
    );

    String category =
        original['category']?.toString() ?? clothingCategories.first;

    String imageBase64 =
        original['imageBase64']?.toString() ?? '';

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: cream,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return Padding(
              padding: EdgeInsets.only(
                left: 20,
                right: 20,
                top: 20,
                bottom: MediaQuery.of(context).viewInsets.bottom + 20,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Edit Clothing',
                      style: TextStyle(
                        color: forest,
                        fontSize: 21,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 18),
                    GestureDetector(
                      onTap: () async {
                        final image = await _pickImage();

                        if (image != null) {
                          setSheetState(() {
                            imageBase64 = image;
                          });
                        }
                      },
                      child: _imagePreview(imageBase64),
                    ),
                    const SizedBox(height: 15),
                    TextField(
                      controller: nameController,
                      decoration: const InputDecoration(
                        labelText: 'Clothing name',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: priceController,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Purchase price (₹)',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      value: clothingCategories.contains(category)
                          ? category
                          : clothingCategories.first,
                      decoration: const InputDecoration(
                        labelText: 'Category',
                        border: OutlineInputBorder(),
                      ),
                      items: clothingCategories.map((value) {
                        return DropdownMenuItem(
                          value: value,
                          child: Text(value),
                        );
                      }).toList(),
                      onChanged: (value) {
                        if (value != null) {
                          setSheetState(() => category = value);
                        }
                      },
                    ),
                    const SizedBox(height: 18),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed: () async {
                          final name = nameController.text.trim();
                          final price = double.tryParse(
                            priceController.text.trim(),
                          );

                          if (name.isEmpty ||
                              price == null ||
                              price < 0) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Enter a valid name and price.',
                                ),
                              ),
                            );
                            return;
                          }

                          final updated = <String, dynamic>{
                            ...original,
                            'name': name,
                            'category': category,
                            'price': price,
                            'imageBase64': imageBase64,
                          };

                          Navigator.pop(sheetContext);

                          // Existing callbacks do not include onUpdate.
                          // Replace the old item while preserving its data.
                          await widget.onUpdate(index, updated);

                          if (!mounted) return;

                          ScaffoldMessenger.of(this.context).showSnackBar(
                            const SnackBar(
                              content: Text('Clothing details updated.'),
                              backgroundColor: forest,
                            ),
                          );
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: forest,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.all(15),
                        ),
                        child: const Text('Save Changes'),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );

    nameController.dispose();
    priceController.dispose();
  }

  Widget _imagePreview(String imageBase64) {
    Widget content;

    if (imageBase64.isNotEmpty) {
      try {
        content = Image.memory(
          base64Decode(imageBase64),
          width: double.infinity,
          height: 150,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => const Icon(
            Icons.broken_image,
            color: forest,
            size: 40,
          ),
        );
      } catch (_) {
        content = const Icon(
          Icons.add_a_photo_outlined,
          color: forest,
          size: 40,
        );
      }
    } else {
      content = const Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.add_a_photo_outlined,
            color: forest,
            size: 38,
          ),
          SizedBox(height: 8),
          Text(
            'Upload clothing photo',
            style: TextStyle(color: forest),
          ),
        ],
      );
    }

    return Container(
      height: 150,
      width: double.infinity,
      decoration: BoxDecoration(
        color: lightGreen,
        borderRadius: BorderRadius.circular(16),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Center(child: content),
      ),
    );
  }

  Future<void> _confirmDelete(int index) async {
    final item = widget.clothes[index];
    final name = item['name']?.toString() ?? 'this clothing item';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Delete clothing?'),
          content: Text('Are you sure you want to delete "$name"?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text(
                'Delete',
                style: TextStyle(color: Colors.red),
              ),
            ),
          ],
        );
      },
    );

    if (confirmed == true) {
      await widget.onDelete(index);
    }
  }

  @override
  Widget build(BuildContext context) {
    final filteredClothes = widget.clothes.asMap().entries.where((entry) {
      if (selectedFilter == 'All') return true;
      return entry.value['category'] == selectedFilter;
    }).toList();

    return Column(
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(20),
          color: forest,
          child: Text(
            '${widget.clothes.length} Clothing Items',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 23,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(16),
          child: SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: showAddSheet,
              icon: const Icon(Icons.add),
              label: const Text('Add Clothes'),
              style: ElevatedButton.styleFrom(
                backgroundColor: forest,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.all(15),
              ),
            ),
          ),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 18),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              'Categories',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: forest,
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 45,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            children: ['All', ...clothingCategories].map((category) {
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: ChoiceChip(
                  label: Text(category),
                  selected: selectedFilter == category,
                  selectedColor: beige,
                  onSelected: (_) {
                    setState(() => selectedFilter = category);
                  },
                ),
              );
            }).toList(),
          ),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(18, 20, 18, 10),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              'Your Clothes',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: forest,
              ),
            ),
          ),
        ),
        Expanded(
          child: filteredClothes.isEmpty
              ? Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(
                        Icons.checkroom,
                        size: 65,
                        color: forest,
                      ),
                      const SizedBox(height: 15),
                      Text(
                        widget.clothes.isEmpty
                            ? 'Your wardrobe is empty'
                            : 'No clothes in this category',
                        style: const TextStyle(
                          color: Colors.grey,
                          fontSize: 16,
                        ),
                      ),
                      if (widget.clothes.isEmpty)
                        TextButton(
                          onPressed: showAddSheet,
                          child: const Text(
                            'Add your first clothing item',
                          ),
                        ),
                    ],
                  ),
                )
              : GridView.builder(
                  padding: const EdgeInsets.all(12),
                  gridDelegate:
                      const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    childAspectRatio: 0.72,
                  ),
                  itemCount: filteredClothes.length,
                  itemBuilder: (context, index) {
                    final entry = filteredClothes[index];
                    final item = entry.value;
                    final originalIndex = entry.key;

                    final wearCount =
                        (item['wearCount'] as num?)?.toInt() ?? 0;
                    final price =
                        (item['price'] as num?)?.toDouble() ?? 0;
                    final cpw =
                        wearCount == 0 ? price : price / wearCount;
                    final image =
                        item['imageBase64']?.toString() ?? '';

                    return Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Container(
                              width: double.infinity,
                              decoration: BoxDecoration(
                                color: lightGreen,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: image.isNotEmpty
                                  ? ClipRRect(
                                      borderRadius: BorderRadius.circular(12),
                                      child: Image.memory(
                                        base64Decode(image),
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, __, ___) =>
                                            const Icon(
                                          Icons.broken_image,
                                          size: 48,
                                          color: forest,
                                        ),
                                      ),
                                    )
                                  : const Icon(
                                      Icons.checkroom,
                                      size: 48,
                                      color: forest,
                                    ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            item['name']?.toString() ?? '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              color: forest,
                            ),
                          ),
                          Text(
                            item['category']?.toString() ?? '',
                            style: const TextStyle(
                              color: Colors.grey,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 5),
                          Row(
                            children: [
                              const Text(
                                'Color ',
                                style: TextStyle(fontSize: 11),
                              ),
                              Container(
                                width: 15,
                                height: 15,
                                decoration: BoxDecoration(
                                  color: _colorFromHex(
                                    item['dominantHexCode']?.toString() ??
                                        '#E9DFCF',
                                  ),
                                  shape: BoxShape.circle,
                                  border: Border.all(color: Colors.grey),
                                ),
                              ),
                              const Spacer(),
                              Text(
                                '$wearCount wears',
                                style: const TextStyle(fontSize: 10),
                              ),
                            ],
                          ),
                          Text(
                            'CPW: ₹${cpw.toStringAsFixed(0)}',
                            style: const TextStyle(
                              color: forest,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Expanded(
                                child: TextButton(
                                  onPressed: () async {
                                    await widget.onLogWear(originalIndex);
                                  },
                                  child: const Text(
                                    'Log Wear',
                                    style: TextStyle(fontSize: 11),
                                  ),
                                ),
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                tooltip: 'Edit clothing',
                                onPressed: () => _editClothing(originalIndex),
                                icon: const Icon(
                                  Icons.edit_outlined,
                                  color: forest,
                                  size: 20,
                                ),
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                tooltip: 'Delete clothing',
                                onPressed: () => _confirmDelete(originalIndex),
                                icon: const Icon(
                                  Icons.delete_outline,
                                  color: Colors.red,
                                  size: 20,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Color _colorFromHex(String hex) {
    try {
      final value = hex.replaceAll('#', '');
      return Color(int.parse('FF$value', radix: 16));
    } catch (_) {
      return beige;
    }
  }
}


class DiscoverPage extends StatefulWidget {
  final List<Map<String, dynamic>> clothes;
 final Future<void> Function(List<String>) onReused;

  const DiscoverPage({
    super.key,
    required this.clothes,
    required this.onReused,
  });

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage> {
  String selectedOccasion = 'Casual';
  String selectedWeather = 'Any weather';

  final Set<String> _favourites = {};
  bool _loadingFavourites = true;

  @override
  void initState() {
    super.initState();
    _loadFavourites();
  }

  // Create a stable key for each outfit.
  String _outfitKey(List<Map<String, dynamic>> items) {
    final names = items.map((item) {
      return item['id']?.toString() ??
          item['name']?.toString() ??
          'unknown';
    }).toList();

    names.sort();

    return names.join('|');
  }

  // Load saved favourite outfits.
  Future<void> _loadFavourites() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList('favorite_outfits') ?? [];

      if (!mounted) return;

      setState(() {
        _favourites.addAll(saved);
        _loadingFavourites = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadingFavourites = false;
        });
      }
    }
  }

  // Save or remove a favourite.
  Future<void> _toggleFavourite(
    List<Map<String, dynamic>> items,
  ) async {
    final key = _outfitKey(items);

    setState(() {
      if (_favourites.contains(key)) {
        _favourites.remove(key);
      } else {
        _favourites.add(key);
      }
    });

    try {
      final prefs = await SharedPreferences.getInstance();

      await prefs.setStringList(
        'favorite_outfits',
        _favourites.toList(),
      );

      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _favourites.contains(key)
                ? 'Outfit added to favourites!'
                : 'Outfit removed from favourites.',
          ),
          backgroundColor: forest,
        ),
      );
    } catch (_) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not save favourite outfit.'),
        ),
      );
    }
  }

  // Smart Rewear: recommend outfits containing the least-worn clothes first.
  List<Map<String, dynamic>> _generateOutfits() {
    int wearCount(Map<String, dynamic> item) {
      final value = item['wearCount'];
      if (value is num) return value.toInt();
      return int.tryParse(value?.toString() ?? '0') ?? 0;
    }

    final tops = widget.clothes
        .where((item) => item['category'] == 'Tops')
        .toList()
      ..sort((a, b) => wearCount(a).compareTo(wearCount(b)));

    final bottoms = widget.clothes
        .where((item) => item['category'] == 'Bottoms')
        .toList()
      ..sort((a, b) => wearCount(a).compareTo(wearCount(b)));

    final dresses = widget.clothes
        .where((item) => item['category'] == 'Dresses')
        .toList()
      ..sort((a, b) => wearCount(a).compareTo(wearCount(b)));

    final outfits = <Map<String, dynamic>>[];

    for (final dress in dresses) {
      outfits.add({
        'title': '$selectedOccasion Dress Look',
        'items': [dress],
      });
    }

    for (final top in tops) {
      for (final bottom in bottoms) {
        outfits.add({
          'title': '$selectedOccasion Combination',
          'items': [top, bottom],
        });
      }
    }

    // Rank complete outfits by their combined wear count (lowest first).
    outfits.sort((a, b) {
      final aItems = a['items'] as List<Map<String, dynamic>>;
      final bItems = b['items'] as List<Map<String, dynamic>>;
      final aWear = aItems.fold<int>(0, (sum, item) => sum + wearCount(item));
      final bWear = bItems.fold<int>(0, (sum, item) => sum + wearCount(item));
      return aWear.compareTo(bWear);
    });

    return outfits.take(8).toList();
  }

  Future<void> _markOutfitWorn(
    List<Map<String, dynamic>> items,
  ) async {
   final itemIds = items
    .map((item) => item['id']?.toString())
    .whereType<String>()
    .toList();

await widget.onReused(itemIds);

    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Outfit marked as reused!',
        ),
        backgroundColor: forest,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final outfits = _generateOutfits();

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 25),

          const Icon(
            Icons.auto_awesome,
            size: 55,
            color: forest,
          ),

          const SizedBox(height: 12),

          const Text(
            'Discover Your Style',
            style: TextStyle(
              fontSize: 27,
              fontWeight: FontWeight.bold,
              color: forest,
            ),
          ),

          const SizedBox(height: 8),

          const Text(
            'Find new ways to style what you already own.',
            style: TextStyle(color: Colors.grey),
          ),

          const SizedBox(height: 25),

          const Text(
            'Choose an occasion',
            style: TextStyle(
              color: forest,
              fontWeight: FontWeight.bold,
              fontSize: 16,
            ),
          ),

          const SizedBox(height: 10),

          Wrap(
            spacing: 8,
            children: [
              'Casual',
              'College',
              'Party',
              'Work',
            ].map((value) {
              return ChoiceChip(
                label: Text(value),
                selected: selectedOccasion == value,
                selectedColor: beige,
                onSelected: (_) {
                  setState(() {
                    selectedOccasion = value;
                  });
                },
              );
            }).toList(),
          ),

          const SizedBox(height: 20),

          const Text(
            'Weather preference',
            style: TextStyle(
              color: forest,
              fontWeight: FontWeight.bold,
              fontSize: 16,
            ),
          ),

          const SizedBox(height: 10),

          Wrap(
            spacing: 8,
            children: [
              'Any weather',
              'Hot',
              'Cold',
              'Rainy',
            ].map((value) {
              return ChoiceChip(
                label: Text(value),
                selected: selectedWeather == value,
                selectedColor: beige,
                onSelected: (_) {
                  setState(() {
                    selectedWeather = value;
                  });
                },
              );
            }).toList(),
          ),

          const SizedBox(height: 12),

          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: lightGreen,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.wb_sunny_outlined,
                  color: forest,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    selectedWeather == 'Any weather'
                        ? 'Showing outfit ideas for any weather.'
                        : 'Selected weather: $selectedWeather. '
                            'Choose clothing appropriate for these conditions.',
                    style: const TextStyle(
                      color: forest,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 25),

          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Expanded(
                child: Text(
                  'Your outfit suggestions',
                  style: TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.bold,
                    color: forest,
                  ),
                ),
              ),
              Text(
                '${outfits.length} looks',
                style: const TextStyle(
                  color: Colors.grey,
                  fontSize: 12,
                ),
              ),
            ],
          ),

          const SizedBox(height: 12),

          if (widget.clothes.isEmpty)
            _emptyCloset()
          else if (outfits.isEmpty)
            _noOutfits()
          else
            ...outfits.map((outfit) {
              final items =
                  List<Map<String, dynamic>>.from(
                outfit['items'] as List,
              );

              final key = _outfitKey(items);

              return _buildOutfitCard(
                title: outfit['title'] as String,
                items: items,
                isFavourite: _favourites.contains(key),
              );
            }),

          const SizedBox(height: 25),

          const Text(
            'Your Favourite Outfits',
            style: TextStyle(
              color: forest,
              fontSize: 19,
              fontWeight: FontWeight.bold,
            ),
          ),

          const SizedBox(height: 10),

          _buildFavouriteSection(outfits),

          const SizedBox(height: 25),

          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) =>
                        const VirtualTryOnPage(),
                  ),
                );
              },
              icon: const Icon(Icons.auto_awesome),
              label: const Text('AI Virtual Try-On'),
              style: ElevatedButton.styleFrom(
                backgroundColor: forest,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.all(16),
              ),
            ),
          ),

          const SizedBox(height: 20),
        ],
      ),
    );
  }

  // Outfit card.
  Widget _buildOutfitCard({
    required String title,
    required List<Map<String, dynamic>> items,
    required bool isFavourite,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(17),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    color: forest,
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
              ),
              IconButton(
                onPressed: () => _toggleFavourite(items),
                icon: Icon(
                  isFavourite
                      ? Icons.favorite
                      : Icons.favorite_border,
                  color: Colors.red,
                ),
                tooltip: 'Save favourite',
              ),
            ],
          ),

          const SizedBox(height: 10),

          ...items.map(_buildClothingRow),

          const SizedBox(height: 12),

          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: () => _markOutfitWorn(items),
              icon: const Icon(Icons.checkroom),
              label: const Text('Mark Outfit as Worn'),
              style: ElevatedButton.styleFrom(
                backgroundColor: forest,
                foregroundColor: Colors.white,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildClothingRow(
    Map<String, dynamic> item,
  ) {
    final name = item['name']?.toString() ?? 'Clothing item';

    final category =
        item['category']?.toString() ?? 'Other';

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          _clothingImage(item),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    color: forest,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  category,
                  style: const TextStyle(
                    color: Colors.grey,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          const Icon(
            Icons.check_circle_outline,
            color: forest,
            size: 19,
          ),
        ],
      ),
    );
  }

  Widget _clothingImage(
    Map<String, dynamic> item,
  ) {
    final image = item['imageBase64']?.toString() ?? '';

    if (image.isNotEmpty) {
      try {
        return ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Image.memory(
            base64Decode(image),
            width: 55,
            height: 55,
            fit: BoxFit.cover,
            errorBuilder: (context, error, stackTrace) {
              return _imagePlaceholder();
            },
          ),
        );
      } catch (_) {
        return _imagePlaceholder();
      }
    }

    return _imagePlaceholder();
  }

  Widget _imagePlaceholder() {
    return Container(
      width: 55,
      height: 55,
      decoration: BoxDecoration(
        color: lightGreen,
        borderRadius: BorderRadius.circular(10),
      ),
      child: const Icon(
        Icons.checkroom,
        color: forest,
      ),
    );
  }

  Widget _buildFavouriteSection(
    List<Map<String, dynamic>> outfits,
  ) {
    if (_loadingFavourites) {
      return const Center(
        child: CircularProgressIndicator(
          color: forest,
        ),
      );
    }

    final favourites = outfits.where((outfit) {
      final items =
          List<Map<String, dynamic>>.from(
        outfit['items'] as List,
      );

      return _favourites.contains(_outfitKey(items));
    }).toList();

    if (favourites.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: lightGreen,
          borderRadius: BorderRadius.circular(15),
        ),
        child: const Column(
          children: [
            Icon(
              Icons.favorite_border,
              color: forest,
              size: 35,
            ),
            SizedBox(height: 8),
            Text(
              'No favourite outfits yet.',
              style: TextStyle(
                color: forest,
                fontWeight: FontWeight.w600,
              ),
            ),
            SizedBox(height: 5),
            Text(
              'Tap the heart on an outfit to save it here.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.grey,
                fontSize: 12,
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      children: favourites.map((outfit) {
        final items =
            List<Map<String, dynamic>>.from(
          outfit['items'] as List,
        );

        return _buildOutfitCard(
          title: outfit['title'] as String,
          items: items,
          isFavourite: true,
        );
      }).toList(),
    );
  }

  Widget _emptyCloset() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: lightGreen,
        borderRadius: BorderRadius.circular(16),
      ),
      child: const Column(
        children: [
          Icon(
            Icons.checkroom,
            color: forest,
            size: 45,
          ),
          SizedBox(height: 10),
          Text(
            'Your closet is empty!',
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: forest,
            ),
          ),
          SizedBox(height: 5),
          Text(
            'Add clothing items in Wardrobe to discover outfit ideas.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.grey),
          ),
        ],
      ),
    );
  }

  Widget _noOutfits() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: lightGreen,
        borderRadius: BorderRadius.circular(16),
      ),
      child: const Column(
        children: [
          Icon(
            Icons.style_outlined,
            color: forest,
            size: 40,
          ),
          SizedBox(height: 10),
          Text(
            'Not enough matching clothes',
            style: TextStyle(
              color: forest,
              fontWeight: FontWeight.bold,
            ),
          ),
          SizedBox(height: 6),
          Text(
            'Add a top and a bottom, or a dress, to create outfit combinations.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.grey),
          ),
        ],
      ),
    );
  }
}



// --------------------------------------------------
// PROFILE PAGE
// --------------------------------------------------

class ProfilePage extends StatelessWidget {
  final int totalClothes;
  final int reusedItems;
  final double averageCostPerWear;

  const ProfilePage({
    super.key,
    required this.totalClothes,
    required this.reusedItems,
    required this.averageCostPerWear,
  });

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(22),
      child: Column(
        children: [
          const SizedBox(height: 40),
          const CircleAvatar(
            radius: 48,
            backgroundColor: beige,
            child: Icon(Icons.person, size: 55, color: forest),
          ),
          const SizedBox(height: 18),
          const Text(
            'Fashion Lover',
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.bold,
              color: forest,
            ),
          ),
          const SizedBox(height: 5),
          const Text('ReWear AI Member', style: TextStyle(color: Colors.grey)),
          const SizedBox(height: 35),
          _profileTile(
            Icons.checkroom,
            'Total Clothing Items',
            totalClothes.toString(),
          ),
          _profileTile(
            Icons.recycling,
            'Items Reused / Wear Logs',
            reusedItems.toString(),
          ),
          _profileTile(
            Icons.currency_rupee,
            'Average Cost Per Wear',
            '₹${averageCostPerWear.toStringAsFixed(2)}',
          ),
          _profileTile(Icons.eco, 'Sustainable Fashion', 'Style responsibly'),
          const SizedBox(height: 25),
          const Text(
            'Should I Buy This?',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: forest,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Check whether a new purchase fits your existing wardrobe. '
            'Connect this screen to the purchase-check API to receive '
            'redundancy and compatibility scores.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.grey),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => const PurchaseCheckPage(),
                  ),
                );
              },
              icon: const Icon(Icons.shopping_bag_outlined),
              label: const Text('Check Before You Buy'),
              style: ElevatedButton.styleFrom(
                backgroundColor: forest,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.all(15),
              ),
            ),
          ),

const SizedBox(height: 12),

SizedBox(
  width: double.infinity,
  child: ElevatedButton.icon(
    onPressed: () {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) =>
              const SustainabilityDashboardPage(),
        ),
      );
    },
    icon: const Icon(Icons.analytics_outlined),
    label: const Text('View Sustainability Dashboard'),
    style: ElevatedButton.styleFrom(
      backgroundColor: forest,
      foregroundColor: Colors.white,
      padding: const EdgeInsets.all(15),
    ),
  ),
),

          const SizedBox(height: 30),
          const Text(
            'ReWear AI',
            style: TextStyle(
              fontSize: 20,
              color: forest,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Wear more. Waste less. Stay stylish.',
            style: TextStyle(color: Colors.grey),
          ),
        ],
      ),
    );
  }

  static Widget _profileTile(IconData icon, String title, String value) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
      ),
      child: ListTile(
        leading: Icon(icon, color: forest),
        title: Text(title),
        trailing: Text(
          value,
          style: const TextStyle(color: forest, fontWeight: FontWeight.bold),
        ),
      ),
    );
  }
}

// --------------------------------------------------
// PURCHASE CHECK PAGE - FRONTEND
// --------------------------------------------------


class PurchaseCheckPage extends StatefulWidget {
  const PurchaseCheckPage({super.key});

  @override
  State<PurchaseCheckPage> createState() => _PurchaseCheckPageState();
}

class _PurchaseCheckPageState extends State<PurchaseCheckPage> {
  final ImagePicker _picker = ImagePicker();

  // Mock mode works until Member 2 provides the backend.
  final ApiClient _apiClient = ApiClient(useMock: true);

  String? imageBase64;
  bool isLoading = false;

  PurchaseCheckResult? result;
  String? errorMessage;

  Future<void> pickPurchaseImage() async {
    try {
      final image = await _picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 70,
        maxWidth: 1200,
      );

      if (image == null) return;

      final bytes = await image.readAsBytes();

      setState(() {
        imageBase64 = base64Encode(bytes);
        result = null;
        errorMessage = null;
      });
    } catch (e) {
      setState(() {
        errorMessage = 'Unable to select image: $e';
      });
    }
  }

  Future<void> checkPurchase() async {
    if (imageBase64 == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please upload a product photo first.'),
        ),
      );
      return;
    }

    setState(() {
      isLoading = true;
      result = null;
      errorMessage = null;
    });

    try {
      final response = await _apiClient.checkPurchase(
        imageBase64: imageBase64!,
      );

      if (!mounted) return;

      setState(() {
        result = response;
        isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;

      setState(() {
        errorMessage = 'Purchase analysis failed: $e';
        isLoading = false;
      });
    }
  }

  Widget scoreCard(
    String title,
    String value,
    String description,
    IconData icon,
  ) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        children: [
          Icon(icon, color: forest, size: 30),
          const SizedBox(width: 15),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: forest,
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
                const SizedBox(height: 7),
                Text(
                  value,
                  style: const TextStyle(
                    color: forest,
                    fontSize: 19,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  description,
                  style: const TextStyle(
                    color: Colors.grey,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget buildResults() {
    if (result == null) {
      return const SizedBox.shrink();
    }

    final data = result!;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Your Purchase Analysis',
          style: TextStyle(
            fontSize: 21,
            fontWeight: FontWeight.bold,
            color: forest,
          ),
        ),
        const SizedBox(height: 15),

        scoreCard(
          'Redundancy Score',
          '${data.redundancyScore.toStringAsFixed(0)}%',
          'Higher scores indicate more similarity to clothes you own.',
          Icons.content_copy,
        ),

        scoreCard(
          'Compatibility Score',
          '${data.compatibilityScore.toStringAsFixed(0)}%',
          'How well this item matches your existing wardrobe.',
          Icons.checkroom,
        ),

        scoreCard(
          'Verdict',
          data.verdict,
          'Recommendation based on your existing wardrobe.',
          Icons.lightbulb_outline,
        ),

        if (data.explanation.isNotEmpty) ...[
          const SizedBox(height: 10),
          const Text(
            'Explanation',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: forest,
            ),
          ),
          const SizedBox(height: 8),
          Text(data.explanation),
        ],

        if (data.similarItems.isNotEmpty) ...[
          const SizedBox(height: 18),
          const Text(
            'Similar Items in Your Wardrobe',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: forest,
            ),
          ),
          const SizedBox(height: 8),
          ...data.similarItems.map(
            (item) => ListTile(
              leading: const Icon(
                Icons.checkroom,
                color: forest,
              ),
              title: Text(item),
            ),
          ),
        ],

        if (data.recommendation.isNotEmpty) ...[
          const SizedBox(height: 15),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: lightGreen,
              borderRadius: BorderRadius.circular(15),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'ReWear Recommendation',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: forest,
                    fontSize: 17,
                  ),
                ),
                const SizedBox(height: 8),
                Text(data.recommendation),
              ],
            ),
          ),
        ],
      ],
    );
  }

  @override
  void dispose() {
    _apiClient.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: cream,
      appBar: AppBar(
        title: const Text('Should I Buy This?'),
        backgroundColor: forest,
        foregroundColor: Colors.white,
      ),

      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Before you buy, check your wardrobe.',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.bold,
                color: forest,
              ),
            ),

            const SizedBox(height: 10),

            const Text(
              'Upload a photo of the clothing item you are considering purchasing.',
              style: TextStyle(color: Colors.grey),
            ),

            const SizedBox(height: 20),

            GestureDetector(
              onTap: isLoading ? null : pickPurchaseImage,
              child: Container(
                height: 230,
                width: double.infinity,
                decoration: BoxDecoration(
                  color: lightGreen,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: forest.withOpacity(0.3)),
                ),
                child: imageBase64 == null
                    ? const Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.add_photo_alternate_outlined,
                            size: 55,
                            color: forest,
                          ),
                          SizedBox(height: 10),
                          Text(
                            'Upload purchase photo',
                            style: TextStyle(color: forest),
                          ),
                        ],
                      )
                    : ClipRRect(
                        borderRadius: BorderRadius.circular(18),
                        child: Image.memory(
                          base64Decode(imageBase64!),
                          fit: BoxFit.contain,
                        ),
                      ),
              ),
            ),

            const SizedBox(height: 20),

            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: isLoading ? null : checkPurchase,
                icon: const Icon(Icons.auto_awesome),
                label: Text(
                  isLoading ? 'Analysing...' : 'Analyse Purchase',
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: forest,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.all(17),
                ),
              ),
            ),

            if (isLoading) ...[
              const SizedBox(height: 25),
              const Center(
                child: CircularProgressIndicator(color: forest),
              ),
              const SizedBox(height: 10),
              const Center(
                child: Text('Analysing your wardrobe...'),
              ),
            ],

            if (errorMessage != null) ...[
              const SizedBox(height: 20),
              Text(
                errorMessage!,
                style: const TextStyle(color: Colors.red),
              ),
            ],

            const SizedBox(height: 25),

            buildResults(),
          ],
        ),
      ),
    );
  }
}
Widget _impactCard(IconData icon, String value, String label) {
  return Container(
    padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 5),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Column(
      children: [
        Icon(icon, color: forest, size: 23),
        const SizedBox(height: 8),
        Text(
          value,
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.bold,
            color: forest,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          label,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 10),
        ),
      ],
    ),
  );
}