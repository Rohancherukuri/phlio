// Root application widget: wires the theme and the router together. Kept
// deliberately thin — everything it needs (the router, the theme) is
// assembled elsewhere so this file reads as a one-glance summary of "what
// is the app."

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'router/app_router.dart';
import '../features/social/presentation/widgets/social_video_player.dart';
import '../features/rooms/presentation/widgets/incoming_call_banner.dart';
import 'theme/app_theme.dart';
import '../shared/notifications/notification_center.dart';
import '../shared/notifications/phlio_island.dart';
import '../shared/voice/voice_typing.dart';

class PhlioApp extends ConsumerWidget {
  const PhlioApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    // Starts polling once signed in; the island shows what arrives.
    ref.watch(notificationCenterProvider.select((_) => 0));

    return MaterialApp.router(
      title: 'Phlio',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.dark,
      darkTheme: AppTheme.dark,
      themeMode: ThemeMode.dark,
      routerConfig: router,
      // The builder sits above the router's Navigator. Global controls need
      // their own Overlay ancestor for tooltips, independent of route overlays.
      // Some packages (go_router's pages, country_picker, pdfrx…) still use
      // the old package:flutter/material.dart; the bridge gives them this
      // app's theme and localizations until they move to material_ui.
      builder: (context, child) =>
          // ignore: deprecated_member_use
          MaterialUiCompatibilityBridge(
        child: Overlay.wrap(
            child: Stack(
          children: [
            child!,
            const SocialVideoPlayer(),
            IncomingCallBanner(router: router),
            const PhlioIsland(),
            // Voice typing: a mic above the keyboard in every text field.
            const VoiceTypingButton(),
          ],
        )),
      ),
    );
  }
}
