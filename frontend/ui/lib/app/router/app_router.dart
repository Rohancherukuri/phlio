import '../../shared/content/content_surface.dart';
// App routing (go_router).
//
// Route shape:
//   /splash                          — session bootstrap (see onboarding/presentation/splash_screen.dart)
//   /login, /signup                  — auth flow, outside the bottom-nav shell
//   StatefulShellRoute (bottom nav):  — see app/shell/app_shell.dart
//     /home      — current platform's home (platform picked via the App Tray)
//     /explore   — current platform's discovery surface
//     /profile   — shared across all platforms
//   /activity                        — pushed full-screen (cross-domain feed,
//                                      filtered by the current platform)
//   /rooms/:roomId                   — pushed full-screen room detail
//
// Platforms (Pay, Social, Rooms, Book, Shop, Stream, News, Agent) are NOT
// routes — they are state (`currentPlatformProvider`), flipped from the App
// Tray, quick actions, the create sheet and the Agent plan card. The Home
// and Explore branches render platform-switched `IndexedStack`s so each
// platform keeps its own live surface.
//
// Auth guarding lives entirely in `redirect`, driven by
// `authControllerProvider`'s `AsyncValue<UserEntity?>`: still loading ->
// stay on splash; null -> force to /login (unless already on an auth
// route); non-null -> bounce away from /login|/signup|/splash into /home.
//
// Transitions: pushed destinations use `_fadeThroughPage` — a deliberate
// fade+slight-rise transition rather than each platform's raw default.
// Tab switches inside the bottom-nav shell are intentionally instant (no
// transition) — that's the correct, native feel for a bottom nav, and
// `StatefulShellRoute.indexedStack` gives it for free.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../features/activity/presentation/screens/activity_screen.dart';
import '../../features/authentication/presentation/controllers/auth_controller.dart';
import '../../features/authentication/presentation/screens/login_screen.dart';
import '../../features/authentication/presentation/screens/signup_screen.dart';
import '../../features/onboarding/presentation/splash_screen.dart';
import '../../features/onboarding/presentation/tutorial_screen.dart';
import '../../features/pay/presentation/screens/qr_scanner_screen.dart';
import '../../features/rooms/presentation/screens/dm_screen.dart';
import '../../features/rooms/presentation/screens/call_screen.dart';
import '../../features/rooms/presentation/screens/room_detail_screen.dart';
import '../../features/social/presentation/screens/creator_profile_screen.dart';
import '../shell/app_shell.dart';
import '../shell/platform_explore_screen.dart';
import '../shell/platform_home_screen.dart';
import '../shell/profile_dashboard_screen.dart';
import '../shell/profile_screen.dart';
import '../shell/settings_screen.dart';
import '../shell/account_switcher.dart';
import '../../shared/notifications/notifications_screen.dart';
import '../../features/phlio_agent/presentation/screens/move/move_activity_screen.dart';
import '../../features/rooms/presentation/screens/chats_inbox_screen.dart';
import '../../shared/kids/kids_mode.dart';

/// Bridges Riverpod state changes to `GoRouter`'s `Listenable`-based
/// `refreshListenable` API, so a login/logout immediately re-runs
/// `redirect` instead of waiting for the next navigation event.
class _RouterRefreshNotifier extends ChangeNotifier {
  _RouterRefreshNotifier(Ref ref) {
    ref.listen(authControllerProvider, (_, __) => notifyListeners());
    ref.listen(kidsStatusProvider, (_, __) => notifyListeners());
  }
}

/// A fade + gentle upward-slide page transition — deliberately understated
/// (no full-screen slide-from-the-side, no bounce) so it reads as polish
/// rather than decoration. Used for every pushed destination in the app.
CustomTransitionPage<void> _fadeThroughPage(Widget child) {
  return CustomTransitionPage<void>(
    child: child,
    transitionDuration: const Duration(milliseconds: 260),
    reverseTransitionDuration: const Duration(milliseconds: 200),
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      final curved =
          CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
      return FadeTransition(
        opacity: curved,
        child: Transform.translate(
          offset: Offset(0, (1 - curved.value) * 16),
          child: child,
        ),
      );
    },
  );
}

final routerProvider = Provider<GoRouter>((ref) {
  final refreshNotifier = _RouterRefreshNotifier(ref);
  String? pendingSharedContent;

  return GoRouter(
    initialLocation: '/splash',
    refreshListenable: Listenable.merge([
      refreshNotifier,
      SplashScreen.ready,
      SignupScreen.holdForOnboarding,
    ]),
    redirect: (context, state) {
      final authState = ref.read(authControllerProvider);
      final location = state.matchedLocation;
      if (state.uri.path.startsWith('/shared/') ||
          state.uri.path.startsWith('/creator/'))
        pendingSharedContent = state.uri.path;
      const authRoutes = ['/login', '/signup'];

      // Stay on the splash until the session check resolves and the
      // logo's entrance has played.
      if (authState.isLoading || !SplashScreen.ready.value) {
        return location == '/splash' ? null : '/splash';
      }

      final isSignedIn = authState.valueOrNull != null;
      final onAuthRoute = authRoutes.contains(location);

      if (!isSignedIn && !onAuthRoute) return '/login';
      // A brand-new account finishes onboarding (photo, welcome) first.
      if (isSignedIn &&
          location == '/signup' &&
          SignupScreen.holdForOnboarding.value) return null;
      if (isSignedIn && (onAuthRoute || location == '/splash')) {
        final next = pendingSharedContent;
        pendingSharedContent = null;
        return next ?? '/home';
      }
      if (isSignedIn) pendingSharedContent = null;
      // Kids mode: DMs, Rooms, calls, scan & pay and creator chat are closed.
      if (isSignedIn && ref.read(kidsModeProvider) && kidsLockedRoute(location)) return '/home';
      return null;
    },
    routes: [
      GoRoute(
          path: '/chats',
          pageBuilder: (context, state) =>
              _fadeThroughPage(const ChatsInboxScreen())),
      // The first-run tour (also replayable from Settings).
      GoRoute(
          path: '/tour',
          pageBuilder: (context, state) =>
              _fadeThroughPage(const TutorialScreen())),
      GoRoute(
          path: '/settings',
          pageBuilder: (context, state) =>
              _fadeThroughPage(const SettingsScreen())),
      GoRoute(
          path: '/add-account',
          pageBuilder: (context, state) =>
              _fadeThroughPage(const AddAccountScreen())),
      GoRoute(
          path: '/shared/:platform/:ref',
          pageBuilder: (context, state) => _materialPage(state, ContentDetailScreen(
              path:
                  '${state.pathParameters['platform']}/${state.pathParameters['ref']}'))),
      GoRoute(
          path: '/splash', pageBuilder: (context, state) => _materialPage(state, const SplashScreen())),
      GoRoute(
        path: '/login',
        pageBuilder: (context, state) => _fadeThroughPage(const LoginScreen()),
      ),
      GoRoute(
        path: '/signup',
        pageBuilder: (context, state) => _fadeThroughPage(const SignupScreen()),
      ),
      GoRoute(
        path: '/notifications',
        pageBuilder: (context, state) =>
            _fadeThroughPage(const NotificationsScreen()),
      ),
      GoRoute(
        path: '/activity',
        pageBuilder: (context, state) =>
            _fadeThroughPage(const ActivityScreen()),
      ),
      GoRoute(
        path: '/profile-dashboard',
        pageBuilder: (context, state) => _fadeThroughPage(
          ProfileDashboardScreen(postCount: state.extra as int? ?? 0),
        ),
      ),
      GoRoute(
        path: '/qr-scanner',
        pageBuilder: (context, state) =>
            _fadeThroughPage(const QrScannerScreen()),
      ),
      GoRoute(
        path: '/call/:callId',
        pageBuilder: (context, state) {
          final data = state.extra as Map<String, dynamic>? ?? {};
          return _materialPage(state, CallScreen(
              callId: state.pathParameters['callId']!,
              name: data['name'] as String? ?? 'Call',
              video: data['video'] == true,
              incoming: data['incoming'] == true));
        },
      ),
      GoRoute(
        // Phlio Move activity (notifications and shared links).
        path: '/activity/:id',
        pageBuilder: (context, state) => _materialPage(state, MoveActivityScreen(id: state.pathParameters['id']!)),
      ),
      GoRoute(
        path: '/dm/:username',
        pageBuilder: (context, state) => _fadeThroughPage(
          DmScreen(username: state.pathParameters['username']!),
        ),
      ),
      GoRoute(
        path: '/creator/:username',
        redirect: (context, state) {
          final me = ref.read(authControllerProvider).valueOrNull;
          final target = state.pathParameters['username'];
          return me != null && (target == me.id || target == me.username)
              ? '/profile'
              : null;
        },
        pageBuilder: (context, state) => _fadeThroughPage(
          CreatorProfileScreen(username: state.pathParameters['username']!),
        ),
      ),
      GoRoute(
        path: '/rooms/:roomId',
        pageBuilder: (context, state) => _fadeThroughPage(
          RoomDetailScreen(roomId: state.pathParameters['roomId']!),
        ),
      ),
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) =>
            AppShell(navigationShell: navigationShell),
        branches: [
          StatefulShellBranch(routes: [
            GoRoute(
                path: '/home',
                builder: (context, state) => Consumer(
                    builder: (context, ref, _) => PlatformHomeScreen(
                        key: ValueKey(ref
                            .watch(authControllerProvider)
                            .valueOrNull
                            ?.id)))),
          ]),
          StatefulShellBranch(routes: [
            GoRoute(
                path: '/explore',
                builder: (context, state) => Consumer(
                    builder: (context, ref, _) => PlatformExploreScreen(
                        key: ValueKey(ref
                            .watch(authControllerProvider)
                            .valueOrNull
                            ?.id)))),
          ]),
          StatefulShellBranch(routes: [
            GoRoute(
                path: '/profile',
                builder: (context, state) => Consumer(
                    builder: (context, ref, _) => ProfileScreen(
                        key: ValueKey(ref
                            .watch(authControllerProvider)
                            .valueOrNull
                            ?.id)))),
          ]),
        ],
      ),
    ],
  );
});

/// A platform page transition for routes without a custom one. go_router
/// only picks Material pages by itself under the old
/// package:flutter/material.dart MaterialApp, so pages are built explicitly.
Page<void> _materialPage(GoRouterState state, Widget child) =>
    MaterialPage<void>(key: state.pageKey, child: child);
