import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'core/vehicle.dart';
import 'ui/connect_sheet.dart';
import 'ui/credits.dart';
import 'ui/fly_page.dart';
import 'ui/graphs_page.dart';
import 'ui/more_page.dart';
import 'ui/plan_page.dart';
import 'ui/messages_page.dart';
import 'ui/params_page.dart';
import 'ui/phone_location.dart';
import 'ui/theme.dart';

final vehicle = Vehicle();

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  registerCredits();
  SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle.light);
  runApp(const FlightDeckApp());
  autoConnect(vehicle);
  phoneLocation.start();
  graphData.start(vehicle);
}

class FlightDeckApp extends StatelessWidget {
  const FlightDeckApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'FlightDeck',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        home: const Home(),
      );
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  int _tab = 0;
  int _seenMessages = 0;
  late final StreamSubscription _sub;
  bool _awake = false;

  @override
  void initState() {
    super.initState();
    _sub = vehicle.changes.listen((_) {
      // Keep the screen on while connected to a vehicle.
      final want = vehicle.isOpen;
      if (want != _awake) {
        _awake = want;
        WakelockPlus.toggle(enable: want);
      }
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_tab == 3) _seenMessages = vehicle.messages.length;
    final unread = (vehicle.messages.length - _seenMessages).clamp(0, 99);
    final hasWarn = vehicle.messages.skip(_seenMessages.clamp(0, vehicle.messages.length)).any((m) => m.severity <= 4);
    return Scaffold(
      body: IndexedStack(index: _tab, children: [
        FlyPage(vehicle),
        PlanPage(vehicle),
        ParamsPage(vehicle),
        MessagesPage(vehicle),
        MorePage(vehicle),
      ]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        height: 64,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: [
          const NavigationDestination(icon: Icon(Icons.flight), label: 'Fly'),
          const NavigationDestination(icon: Icon(Icons.route), label: 'Plan'),
          const NavigationDestination(icon: Icon(Icons.tune), label: 'Params'),
          NavigationDestination(
            icon: Badge(
              isLabelVisible: unread > 0,
              backgroundColor: hasWarn ? C.accent : C.borderHi,
              label: Text('$unread'),
              child: const Icon(Icons.chat_bubble_outline),
            ),
            label: 'Messages',
          ),
          const NavigationDestination(icon: Icon(Icons.more_horiz), label: 'More'),
        ],
      ),
    );
  }
}
