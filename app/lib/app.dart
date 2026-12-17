import 'package:flutter/material.dart';

import 'features/magnet/home_page.dart';
import 'features/magnet/magnet_controller.dart';
import 'features/nas/nas_controller.dart';

class JiyiBoxApp extends StatefulWidget {
  const JiyiBoxApp({super.key});

  @override
  State<JiyiBoxApp> createState() => _JiyiBoxAppState();
}

class _JiyiBoxAppState extends State<JiyiBoxApp> {
  late final NasController _nasController;
  late final MagnetController _controller;

  @override
  void initState() {
    super.initState();
    _nasController = NasController();
    _controller = MagnetController(nasController: _nasController);
    _nasController.initialize();
    _controller.initialize();
  }

  @override
  void dispose() {
    _controller.dispose();
    _nasController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const seedColor = Color(0xFF2E5B45);
    return MaterialApp(
      title: '迹忆磁匣 · Jiyi-Box',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: seedColor,
          brightness: Brightness.light,
          surface: const Color(0xFFF6F7F5),
        ),
        scaffoldBackgroundColor: const Color(0xFFF6F7F5),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFFF6F7F5),
          surfaceTintColor: Colors.transparent,
          elevation: 0,
        ),
        cardTheme: const CardThemeData(
          color: Colors.white,
        ),
      ),
      home: HomePage(
        controller: _controller,
        nasController: _nasController,
      ),
    );
  }
}
