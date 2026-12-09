
import 'package:flutter/material.dart';

void main() {
  runApp(const ReWearApp());
}

const Color forest = Color(0xFF244C3A);
const Color cream = Color(0xFFF7F3EA);
const Color beige = Color(0xFFE9DFCF);

class ReWearApp extends StatelessWidget {
  const ReWearApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'ReWear AI',
      theme: ThemeData(
        scaffoldBackgroundColor: cream,
        colorScheme: ColorScheme.fromSeed(seedColor: forest),
        useMaterial3: true,
        fontFamily: 'Roboto',
      ),
      home: const MainScreen(),
    );
  }
}

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  int selectedIndex = 0;

  final List<Widget> pages = const [
    HomePage(),
    WardrobePage(),
    DiscoverPage(),
    ProfilePage(),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(child: pages[selectedIndex]),
      bottomNavigationBar: NavigationBar(
        backgroundColor: Colors.white,
        indicatorColor: beige,
        selectedIndex: selectedIndex,
        onDestinationSelected: (index) {
          setState(() => selectedIndex = index);
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home, color: forest),
            label: 'Home',
          ),
          NavigationDestination(
            icon: Icon(Icons.checkroom_outlined),
            selectedIcon: Icon(Icons.checkroom, color: forest),
            label: 'Wardrobe',
          ),
          NavigationDestination(
            icon: Icon(Icons.auto_awesome_outlined),
            selectedIcon: Icon(Icons.auto_awesome, color: forest),
            label: 'Discover',
          ),
          NavigationDestination(
            icon: Icon(Icons.person_outline),
            selectedIcon: Icon(Icons.person, color: forest),
            label: 'Profile',
          ),
        ],
      ),
    );
  }
}

class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: const [
                  Text(
                    'REWEAR',
                    style: TextStyle(
                      fontSize: 25,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 3,
                      color: forest,
                    ),
                  ),
                  Text(
                    'STYLE MORE. WASTE LESS.',
                    style: TextStyle(
                      fontSize: 9,
                      letterSpacing: 2,
                      color: Colors.black54,
                    ),
                  ),
                ],
              ),
              const CircleAvatar(
                backgroundColor: beige,
                child: Icon(Icons.person_outline, color: forest),
              ),
            ],
          ),

          const SizedBox(height: 32),

          const Text(
            'Hello, Fashion Lover 👋',
            style: TextStyle(fontSize: 15, color: Colors.black54),
          ),
          const SizedBox(height: 6),
          const Text(
  'Your wardrobe,',
  style: TextStyle(
    fontSize: 34,
    height: 1.2,
    fontWeight: FontWeight.bold,
    color: forest,
  ),
),
const Text(
  'reimagined.',
  style: TextStyle(
    fontSize: 34,
    height: 1.2,
    fontWeight: FontWeight.bold,
    color: forest,
  ),
),

          const SizedBox(height: 24),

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
                      'AI STYLE ASSISTANT',
                      style: TextStyle(
                        color: beige,
                        letterSpacing: 2,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                const Text(
                  'Discover a new look from your own closet.',
                  style: TextStyle(
                    fontSize: 23,
                    height: 1.3,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 18),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: beige,
                    foregroundColor: forest,
                  ),
                 onPressed: () {
  Navigator.push(
    context,
    MaterialPageRoute(
      builder: (context) => const DiscoverPage(),
    ),
  );
},
                  child: const Text('Explore outfits →'),
                ),
              ],
            ),
          ),

          const SizedBox(height: 30),

          const Text(
            'Your wardrobe at a glance',
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.bold,
              color: forest,
            ),
          ),
          const SizedBox(height: 14),

          Row(
            children: [
              Expanded(
                child: _statCard(
                  Icons.checkroom,
                  'Total clothes',
                  '0',
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _statCard(
                  Icons.recycling,
                  'Items reused',
                  '0',
                ),
              ),
            ],
          ),

          const SizedBox(height: 28),

          const Text(
            'Explore ReWear',
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.bold,
              color: forest,
            ),
          ),
          const SizedBox(height: 14),

          _featureTile(
            Icons.add_a_photo_outlined,
            'Digital Wardrobe',
            'Add and organise your clothes',
          ),
          _featureTile(
            Icons.auto_awesome,
            'AI Outfit Generator',
            'Create outfits using your wardrobe',
          ),
          _featureTile(
            Icons.insights,
            'Wardrobe Insights',
            'Understand your clothing habits',
          ),
          _featureTile(
            Icons.eco_outlined,
            'Sustainability Tracker',
            'Track your clothing reuse',
          ),

          const SizedBox(height: 20),
          const Center(
            child: Text(
              'Fashion is better when it is sustainable 🌿',
              style: TextStyle(color: forest, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statCard(IconData icon, String title, String value) {
    return Container(
      padding: const EdgeInsets.all(17),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: forest, size: 25),
          const SizedBox(height: 12),
          Text(
            value,
            style: const TextStyle(
              fontSize: 25,
              fontWeight: FontWeight.bold,
              color: forest,
            ),
          ),
          Text(title, style: const TextStyle(fontSize: 12)),
        ],
      ),
    );
  }

  Widget _featureTile(IconData icon, String title, String subtitle) {
    return Container(
      margin: const EdgeInsets.only(bottom: 11),
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          CircleAvatar(
            backgroundColor: beige,
            child: Icon(icon, color: forest),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    color: forest,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 11,
                    color: Colors.black54,
                  ),
                ),
              ],
            ),
          ),
          const Icon(Icons.arrow_forward_ios, size: 14),
        ],
      ),
    );
  }
}

class WardrobePage extends StatelessWidget {
  const WardrobePage({super.key});

  @override
  Widget build(BuildContext context) {
    return _simplePage(
      'My Wardrobe',
      'Your personal digital closet.',
      Icons.checkroom,
    );
  }
}

class DiscoverPage extends StatelessWidget {
  const DiscoverPage({super.key});

  @override
  Widget build(BuildContext context) {
    return _simplePage(
      'Discover',
      'Find new ways to style what you own.',
      Icons.auto_awesome,
    );
  }
}

class ProfilePage extends StatelessWidget {
  const ProfilePage({super.key});

  @override
  Widget build(BuildContext context) {
    return _simplePage(
      'My Profile',
      'Your sustainable fashion journey starts here.',
      Icons.person_outline,
    );
  }
}

Widget _simplePage(String title, String subtitle, IconData icon) {
  return Center(
    child: Padding(
      padding: const EdgeInsets.all(25),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 65, color: forest),
          const SizedBox(height: 20),
          Text(
            title,
            style: const TextStyle(
              fontSize: 27,
              fontWeight: FontWeight.bold,
              color: forest,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.black54),
          ),
        ],
      ),
    ),
  );
}
