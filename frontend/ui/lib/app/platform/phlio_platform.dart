// Phlio platforms — the app-tray navigation model.
//
// Phlio is a super-app of eight platforms (blueprint section 3). The bottom
// nav is Home / Explore / (+) / Profile / Tray; the Tray opens a sheet of
// platform symbols and switching platform re-skins the Home and Explore
// tabs (and defaults the Activity filter) while Profile stays shared.
// Platform state lives in a plain Riverpod `StateProvider` — it survives
// tab switches inside the shell but intentionally resets on app restart
// (each session starts on Social, the product's front door).

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';


enum PhlioPlatform {
  pay('Pay', Icons.account_balance_wallet_outlined, Icons.account_balance_wallet_rounded),
  social('Social', Icons.people_alt_outlined, Icons.people_alt_rounded),
  rooms('Rooms', Icons.forum_outlined, Icons.forum_rounded),
  book('Book', Icons.local_activity_outlined, Icons.local_activity_rounded),
  shop('Shop', Icons.shopping_bag_outlined, Icons.shopping_bag_rounded),
  stream('Stream', Icons.play_circle_outline_rounded, Icons.play_circle_rounded),
  news('News', Icons.newspaper_outlined, Icons.newspaper_rounded),
  agent('Agent', Icons.auto_awesome_outlined, Icons.auto_awesome_rounded);

  const PhlioPlatform(this.label, this.icon, this.activeIcon);

  final String label;
  final IconData icon;
  final IconData activeIcon;

  /// The platform's colour in the tray, the bottom bar and onboarding.
  /// Same as its notification colour (`NotifPlatform` in
  /// shared/notifications/notification_center.dart), so a platform looks the
  /// same in the bottom bar as in its notifications.
  Color get color => switch (this) {
        PhlioPlatform.pay => const Color(0xFFF6C343),
        PhlioPlatform.social => const Color(0xFF8D78FF),
        PhlioPlatform.rooms => const Color(0xFF3DD6C6),
        PhlioPlatform.book => const Color(0xFFE795D7),
        PhlioPlatform.shop => const Color(0xFFFF9F5A),
        PhlioPlatform.stream => const Color(0xFFFF4D5E),
        PhlioPlatform.news => const Color(0xFF4C9BFF),
        PhlioPlatform.agent => const Color(0xFFFFB58F),
      };

  bool get isAvailable => true;
}

/// The platform the shell is currently showing. Defaults to Social —
/// Phlio's front door — on every fresh launch.
final currentPlatformProvider =
    StateProvider<PhlioPlatform>((ref) => PhlioPlatform.social);
