// Kids mode: accounts under 13 get a smaller, safer Phlio.
//
// The server decides (date of birth on the account, GET /kids/status) and
// enforces it: locked areas answer 403, and Social / Stream / Shop only send
// kid-safe content, with strict comment checks (backend/app/domains/kids).
// The app follows along:
//   * the tray offers only Social, Stream and Shop; other platforms, DMs,
//     Rooms, calls and posting show "Ask a grown-up";
//   * accounts without a birthday are asked for it once;
//   * Shop purchases need a parent: their PIN, then the payment sheet asking
//     for card or UPI details (Razorpay test mode, nothing saved);
//   * Settings → Kids mode & parent controls: status and the parent PIN.

import 'dart:async';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:razorpay_flutter/razorpay_flutter.dart';

import '../../app/platform/phlio_platform.dart';
import '../../core/di/service_locator.dart';
import '../../core/network/api_client.dart';
import '../../design_system/colors.dart';
import '../../features/authentication/presentation/controllers/auth_controller.dart';

class KidsStatus {
  const KidsStatus({required this.kidsMode, this.age, this.needsBirthday = false, this.pinSet = false});
  final bool kidsMode;
  final int? age;
  final bool needsBirthday;
  final bool pinSet;

  factory KidsStatus.fromJson(Map j) => KidsStatus(
        kidsMode: j['kids_mode'] == true,
        age: (j['age'] as num?)?.toInt(),
        needsBirthday: j['needs_birthday'] == true,
        pinSet: j['parent_pin_set'] == true,
      );
}

/// The signed-in account's kids-mode status (null when signed out or offline).
final kidsStatusProvider = FutureProvider<KidsStatus?>((ref) async {
  final uid = ref.watch(authControllerProvider.select((v) => v.valueOrNull?.id));
  if (uid == null) return null;
  final res = await getIt<ApiClient>().dio.get<dynamic>('/kids/status');
  return res.data is Map ? KidsStatus.fromJson(res.data as Map) : null;
});

/// True while the account is in kids mode.
final kidsModeProvider = Provider<bool>((ref) => ref.watch(kidsStatusProvider).valueOrNull?.kidsMode ?? false);

/// Platforms open in kids mode.
const kidsPlatforms = {PhlioPlatform.social, PhlioPlatform.stream, PhlioPlatform.shop};

/// App routes closed in kids mode (DMs, Rooms, calls, scan & pay, creator chat).
bool kidsLockedRoute(String location) =>
    const ['/chats', '/dm/', '/rooms/', '/call/', '/qr-scanner', '/creator/'].any(location.startsWith);

const _kidsAccent = Color(0xFF68D7CD);

/// "This is for grown-ups" sheet.
Future<void> showKidsLocked(BuildContext context, {String what = 'This part of Phlio'}) {
  HapticFeedback.selectionClick();
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.lock_rounded, color: _kidsAccent, size: 34),
          const SizedBox(height: 12),
          Text('$what is for grown-ups',
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          const Text(
            "You're using Phlio in kids mode, so you can watch, read and shop kids' things in "
            'Social, Stream and Shop. Ask a parent if you need help.',
            style: TextStyle(color: PhlioColors.textSecondary, height: 1.4),
          ),
          const SizedBox(height: 18),
          SizedBox(
            width: double.infinity,
            child: FilledButton(onPressed: () => Navigator.pop(sheet), child: const Text('OK')),
          ),
        ]),
      ),
    ),
  );
}

/// Small "Kids mode" label for headers.
class KidsModeBadge extends ConsumerWidget {
  const KidsModeBadge({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(kidsModeProvider)) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: _kidsAccent, borderRadius: BorderRadius.circular(20)),
      child: const Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.child_care_rounded, size: 14, color: Colors.black),
        SizedBox(width: 4),
        Text('Kids mode', style: TextStyle(color: Colors.black, fontWeight: FontWeight.w800, fontSize: 12)),
      ]),
    );
  }
}

/// Wraps the app shell: asks for a birthday once (accounts without one) and
/// keeps kids on Social, Stream and Shop.
class KidsModeWatcher extends ConsumerStatefulWidget {
  const KidsModeWatcher({required this.child, super.key});
  final Widget child;
  @override
  ConsumerState<KidsModeWatcher> createState() => _KidsModeWatcherState();
}

class _KidsModeWatcherState extends ConsumerState<KidsModeWatcher> {
  bool _asked = false;

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(kidsStatusProvider).valueOrNull;
    if (status != null && status.needsBirthday && !_asked) {
      _asked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) askBirthday(context, ref);
      });
    }
    if (status?.kidsMode == true && !kidsPlatforms.contains(ref.watch(currentPlatformProvider))) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ref.read(currentPlatformProvider.notifier).state = PhlioPlatform.social;
      });
    }
    return widget.child;
  }
}

/// One-time birthday question for accounts made without one.
Future<void> askBirthday(BuildContext context, WidgetRef ref) async {
  final today = DateTime.now();
  DateTime? picked;
  await showModalBottomSheet<void>(
    context: context,
    isDismissible: false,
    enableDrag: false,
    isScrollControlled: true,
    builder: (sheet) => StatefulBuilder(builder: (context, setState) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text("When's your birthday?", style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            const Text(
              "Phlio uses it to give people under 13 a kids' version of the app. It isn't shown on your "
              'profile, and it can only be set once.',
              style: TextStyle(color: PhlioColors.textSecondary, height: 1.4),
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: 180,
              child: CalendarDatePicker(
                initialDate: DateTime(today.year - 18, today.month, 1),
                firstDate: DateTime(1900),
                lastDate: today,
                initialCalendarMode: DatePickerMode.year,
                onDateChanged: (d) => setState(() => picked = d),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: picked == null
                    ? null
                    : () async {
                        try {
                          final d = picked!;
                          await getIt<ApiClient>().dio.post<dynamic>('/kids/birthday', data: {
                            'date_of_birth':
                                '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}',
                          });
                          ref.invalidate(kidsStatusProvider);
                          if (sheet.mounted) Navigator.pop(sheet);
                        } on DioException catch (e) {
                          final detail = e.response?.data is Map ? '${(e.response!.data as Map)['detail'] ?? ''}' : '';
                          if (sheet.mounted) {
                            ScaffoldMessenger.of(sheet).showSnackBar(
                                SnackBar(content: Text(detail.isEmpty ? 'Could not save. Try again.' : detail)));
                          }
                        }
                      },
                child: Text(picked == null
                    ? 'Choose your birthday'
                    : 'Save ${picked!.day}/${picked!.month}/${picked!.year}'),
              ),
            ),
          ]),
        ),
      );
    }),
  );
}

/// Asks a parent for the PIN; returns a short-lived approval token or null.
Future<String?> askParentApproval(BuildContext context) async {
  final pin = TextEditingController();
  String? error;
  bool busy = false;
  final token = await showDialog<String>(
    context: context,
    builder: (dialog) => StatefulBuilder(builder: (context, setState) {
      Future<void> submit() async {
        if (busy) return;
        setState(() {
          busy = true;
          error = null;
        });
        try {
          final res = await getIt<ApiClient>().dio.post<dynamic>('/kids/parent/approve', data: {'pin': pin.text});
          if (dialog.mounted) Navigator.pop(dialog, (res.data as Map)['token'] as String);
        } on DioException catch (e) {
          final detail = e.response?.data is Map ? '${(e.response!.data as Map)['detail'] ?? ''}' : '';
          setState(() => error = detail.isEmpty ? 'Could not check the PIN.' : detail);
        } finally {
          if (dialog.mounted) setState(() => busy = false);
        }
      }

      return AlertDialog(
        icon: const Icon(Icons.family_restroom_rounded, color: _kidsAccent, size: 34),
        title: const Text('Ask a parent'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('A parent needs to enter the parent PIN to buy this.', textAlign: TextAlign.center),
          const SizedBox(height: 14),
          TextField(
            controller: pin,
            autofocus: true,
            obscureText: true,
            keyboardType: TextInputType.number,
            maxLength: 6,
            textAlign: TextAlign.center,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            onSubmitted: (_) => submit(),
            decoration: InputDecoration(counterText: '', hintText: 'Parent PIN', errorText: error),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel')),
          FilledButton(onPressed: busy ? null : submit, child: const Text('Approve')),
        ],
      );
    }),
  );
  pin.dispose();
  return token;
}

String _requestId() {
  final random = Random.secure();
  final hex = List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-4${hex.substring(13, 16)}-a${hex.substring(17, 20)}-${hex.substring(20)}';
}

/// Kids' Shop purchase: parent PIN, then the payment sheet asking for card
/// or UPI details (Razorpay test mode; no saved cards or wallets). Returns
/// true when the payment went through.
Future<bool> kidsCheckout(BuildContext context,
    {required int amountMinorUnits, required String currency, required String description}) async {
  void say(String text) {
    if (context.mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(text)));
  }
  if (kIsWeb || !(defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS)) {
    say('Ask a parent to buy this on a phone.');
    return false;
  }
  if (currency != 'INR') {
    say('Kids checkout supports prices in rupees only.');
    return false;
  }
  final token = await askParentApproval(context);
  if (token == null || !context.mounted) return false;
  final api = getIt<ApiClient>().dio;
  final headers = {'X-Parent-Approval': token};
  Map order;
  try {
    order = (await api.post<dynamic>('/pay/gateway/orders',
            data: {'amount_minor_units': amountMinorUnits.clamp(100, 10000000), 'request_id': _requestId()},
            options: Options(headers: headers)))
        .data as Map;
  } on DioException catch (e) {
    final detail = e.response?.data is Map ? '${(e.response!.data as Map)['detail'] ?? ''}' : '';
    say(detail.isEmpty ? 'Checkout is unavailable right now.' : detail);
    return false;
  }
  final done = Completer<bool>();
  final checkout = Razorpay();
  checkout.on(Razorpay.EVENT_PAYMENT_SUCCESS, (PaymentSuccessResponse r) async {
    try {
      final result = (await api.post<dynamic>('/pay/gateway/orders/${order['id']}/verify',
              data: {'payment_id': r.paymentId, 'signature': r.signature}, options: Options(headers: headers)))
          .data as Map;
      if (!done.isCompleted) done.complete(result['status'] == 'success');
    } catch (_) {
      if (!done.isCompleted) done.complete(false);
    }
  });
  checkout.on(Razorpay.EVENT_PAYMENT_ERROR, (PaymentFailureResponse _) {
    if (!done.isCompleted) done.complete(false);
  });
  checkout.on(Razorpay.EVENT_EXTERNAL_WALLET, (ExternalWalletResponse _) {
    if (!done.isCompleted) done.complete(false);
  });
  checkout.open({
    'key': order['key_id'],
    'order_id': order['order_id'],
    'amount': order['amount'],
    'currency': 'INR',
    'name': 'Phlio Shop',
    'description': description.length > 60 ? '${description.substring(0, 57)}…' : description,
    // Card or UPI details every time: no saved cards, wallets or pay-later.
    'remember_customer': false,
    'method': {'card': true, 'upi': true, 'netbanking': false, 'wallet': false, 'paylater': false, 'emi': false},
    'theme': {'color': '#68D7CD'},
  });
  final ok = await done.future;
  checkout.clear();
  say(ok ? 'Paid (test mode). Thanks, grown-up!' : "The payment didn't go through.");
  return ok;
}

/// Settings → Kids mode & parent controls.
class KidsModeScreen extends ConsumerStatefulWidget {
  const KidsModeScreen({super.key});
  @override
  ConsumerState<KidsModeScreen> createState() => _KidsModeScreenState();
}

class _KidsModeScreenState extends ConsumerState<KidsModeScreen> {
  final _pin = TextEditingController(), _current = TextEditingController();
  String? _message;
  bool _busy = false;

  @override
  void dispose() {
    _pin.dispose();
    _current.dispose();
    super.dispose();
  }

  Future<void> _savePin(bool change) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await getIt<ApiClient>().dio.put<dynamic>('/kids/parent/pin', data: {
        'pin': _pin.text,
        if (change) 'current_pin': _current.text,
      });
      _pin.clear();
      _current.clear();
      ref.invalidate(kidsStatusProvider);
      setState(() => _message = 'Parent PIN saved.');
    } on DioException catch (e) {
      final detail = e.response?.data is Map ? '${(e.response!.data as Map)['detail'] ?? ''}' : '';
      setState(() => _message = detail.isEmpty ? 'Use 4 to 6 digits.' : detail);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(kidsStatusProvider);
    final s = status.valueOrNull;
    final kid = s?.kidsMode == true;
    InputDecoration field(String hint) => InputDecoration(
        hintText: hint, counterText: '', border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)));
    return Scaffold(
      appBar: AppBar(title: const Text('Kids mode & parent controls')),
      body: ListView(padding: const EdgeInsets.fromLTRB(18, 8, 18, 32), children: [
        if (status.isLoading) const LinearProgressIndicator(),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: kid ? _kidsAccent.withValues(alpha: .14) : PhlioColors.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: kid ? _kidsAccent : PhlioColors.border),
          ),
          child: Row(children: [
            Icon(kid ? Icons.child_care_rounded : Icons.person_rounded, color: kid ? _kidsAccent : Colors.white, size: 30),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                s == null
                    ? 'Checking…'
                    : s.needsBirthday
                        ? 'Add your birthday to finish setting up your account.'
                        : kid
                            ? 'Kids mode is on (age ${s.age}). It turns off automatically at 13.'
                            : 'This account is 13 or older, so kids mode is off.',
                style: const TextStyle(fontWeight: FontWeight.w700, height: 1.35),
              ),
            ),
          ]),
        ),
        if (s?.needsBirthday == true)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: FilledButton(onPressed: () => askBirthday(context, ref), child: const Text('Add birthday')),
          ),
        const SizedBox(height: 22),
        const Text('In kids mode', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
        const SizedBox(height: 8),
        for (final (icon, text) in const [
          (Icons.check_circle_outline_rounded, 'Social, Stream and Shop show kids content only'),
          (Icons.check_circle_outline_rounded, 'Comments are checked strictly: no bad words, links, contact details or meet-ups'),
          (Icons.check_circle_outline_rounded, 'Buying anything needs a parent PIN, then card or UPI details'),
          (Icons.lock_outline_rounded, 'Locked: messages, Rooms, calls, Pay, Book, News, Foxy AI and posting'),
        ])
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(icon, size: 18, color: icon == Icons.lock_outline_rounded ? PhlioColors.textMuted : _kidsAccent),
              const SizedBox(width: 10),
              Expanded(child: Text(text, style: const TextStyle(color: PhlioColors.textSecondary, height: 1.35))),
            ]),
          ),
        const SizedBox(height: 22),
        const Text('Parent PIN', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
        const SizedBox(height: 4),
        Text(
          s?.pinSet == true
              ? 'A parent PIN is set. Enter it to change it.'
              : 'Parents: set a 4–6 digit PIN. It approves purchases in kids mode. Keep it to yourself.',
          style: const TextStyle(color: PhlioColors.textMuted, fontSize: 13),
        ),
        const SizedBox(height: 12),
        if (s?.pinSet == true) ...[
          TextField(
            controller: _current,
            obscureText: true,
            maxLength: 6,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: field('Current PIN'),
          ),
          const SizedBox(height: 10),
        ],
        TextField(
          controller: _pin,
          obscureText: true,
          maxLength: 6,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: field(s?.pinSet == true ? 'New PIN' : 'New parent PIN'),
        ),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: _busy ? null : () => _savePin(s?.pinSet == true),
          child: Text(s?.pinSet == true ? 'Change PIN' : 'Set parent PIN'),
        ),
        if (_message != null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(_message!, style: const TextStyle(color: PhlioColors.textSecondary)),
          ),
      ]),
    );
  }
}
