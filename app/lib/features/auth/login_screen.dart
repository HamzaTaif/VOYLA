import 'package:flutter/material.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';

class LoginScreen extends StatefulWidget {
  final ViolaAppState state;
  const LoginScreen({super.key, required this.state});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _userCtrl = TextEditingController(text: 'owner');
  final _passCtrl = TextEditingController(text: 'owner123');
  late final TextEditingController _urlCtrl;
  bool _loading = false;
  bool _obscurePass = true;
  bool _showServerConfig = false;
  String? _errorMessage;

  static const _demoAccounts = [
    ('Owner', 'owner', 'owner123'),
    ('Manager', 'manager', 'manager123'),
  ];

  @override
  void initState() {
    super.initState();
    _urlCtrl = TextEditingController(text: widget.state.api.baseUrl);
  }

  @override
  void dispose() {
    _userCtrl.dispose();
    _passCtrl.dispose();
    _urlCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final username = _userCtrl.text.trim();
    final password = _passCtrl.text;
    if (username.isEmpty || password.isEmpty) {
      setState(() => _errorMessage = 'Enter both your username and password.');
      return;
    }
    setState(() {
      _loading = true;
      _errorMessage = null;
    });
    try {
      await widget.state.setServerUrl(_urlCtrl.text);
      await widget.state.login(username, password);
    } catch (e) {
      if (mounted) {
        setState(() => _errorMessage = friendlyError(e));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: ViolaColors.canvas,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(ViolaSpace.s24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Container(
                padding: const EdgeInsets.all(ViolaSpace.s24),
                decoration: BoxDecoration(
                  color: ViolaColors.surface,
                  borderRadius: BorderRadius.circular(ViolaRadius.lg),
                  border: Border.all(color: ViolaColors.border, width: 1),
                  boxShadow: const [
                    BoxShadow(color: Color(0x0D1A1E2E), blurRadius: 24, offset: Offset(0, 8)),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const ViolaLogo(size: 56, radius: ViolaRadius.md),
                        const SizedBox(width: ViolaSpace.s12),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Voila', style: ViolaType.heading24),
                              Text('Taste The Moments • Owner & Manager', style: ViolaType.body14),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: ViolaSpace.s24),
                    AnimatedSize(
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                      child: _errorMessage == null
                          ? const SizedBox.shrink()
                          : Padding(
                              padding: const EdgeInsets.only(bottom: ViolaSpace.s16),
                              child: Container(
                                padding: const EdgeInsets.all(ViolaSpace.s12),
                                decoration: BoxDecoration(
                                  color: ViolaColors.dangerBg,
                                  borderRadius: BorderRadius.circular(ViolaRadius.md),
                                  border: Border.all(color: ViolaColors.dangerBorder),
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Icon(Icons.error_outline, color: ViolaColors.danger, size: 20),
                                    const SizedBox(width: ViolaSpace.s8),
                                    Expanded(
                                      child: Text(
                                        _errorMessage!,
                                        style: ViolaType.body14Semi.copyWith(color: ViolaColors.danger),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                    ),
                    TextField(
                      controller: _userCtrl,
                      enabled: !_loading,
                      autofillHints: const [AutofillHints.username],
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: 'Username or email',
                        prefixIcon: Icon(Icons.person_outline),
                      ),
                    ),
                    const SizedBox(height: ViolaSpace.s12),
                    TextField(
                      controller: _passCtrl,
                      enabled: !_loading,
                      obscureText: _obscurePass,
                      autofillHints: const [AutofillHints.password],
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _submit(),
                      decoration: InputDecoration(
                        labelText: 'Password',
                        prefixIcon: const Icon(Icons.lock_outline),
                        suffixIcon: IconButton(
                          tooltip: _obscurePass ? 'Show password' : 'Hide password',
                          onPressed: () => setState(() => _obscurePass = !_obscurePass),
                          icon: Icon(_obscurePass ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                        ),
                      ),
                    ),
                    const SizedBox(height: ViolaSpace.s8),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => setState(() => _showServerConfig = !_showServerConfig),
                        icon: const Icon(Icons.dns_outlined, size: 18),
                        label: Text(
                          _showServerConfig ? 'Hide server address' : 'Server address',
                        ),
                      ),
                    ),
                    AnimatedSize(
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                      child: !_showServerConfig
                          ? const SizedBox.shrink()
                          : Padding(
                              padding: const EdgeInsets.only(top: ViolaSpace.s4, bottom: ViolaSpace.s12),
                              child: TextField(
                                controller: _urlCtrl,
                                enabled: !_loading,
                                keyboardType: TextInputType.url,
                                decoration: InputDecoration(
                                  labelText: 'Server address',
                                  hintText: 'https://pos.yourcafe.pk or http://192.168.1.10:8080',
                                  prefixIcon: const Icon(Icons.link_outlined),
                                  suffixIcon: _urlCtrl.text.trim() != ViolaAppState.defaultServerUrl
                                      ? IconButton(
                                          tooltip: 'Use default server',
                                          onPressed: _loading
                                              ? null
                                              : () => setState(() => _urlCtrl.text = ViolaAppState.defaultServerUrl),
                                          icon: const Icon(Icons.restart_alt_outlined),
                                        )
                                      : null,
                                ),
                              ),
                            ),
                    ),
                    const SizedBox(height: ViolaSpace.s12),
                    ElevatedButton(
                      onPressed: _loading ? null : _submit,
                      child: _loading
                          ? const Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                SizedBox(
                                  height: 18,
                                  width: 18,
                                  child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                                ),
                                SizedBox(width: ViolaSpace.s8),
                                Text('Signing in...'),
                              ],
                            )
                          : const Text('Sign in'),
                    ),
                    if (_loading) ...[
                      const SizedBox(height: ViolaSpace.s8),
                      Text(
                        'Connecting to the server… First wake-up can take up to 30 seconds.',
                        textAlign: TextAlign.center,
                        style: ViolaType.caption12.copyWith(color: ViolaColors.muted),
                      ),
                    ],
                    const SizedBox(height: ViolaSpace.s24),
                    const Divider(),
                    const SizedBox(height: ViolaSpace.s12),
                    Row(
                      children: [
                        const Expanded(
                          child: Text('Demo accounts', style: ViolaType.caption12Semi),
                        ),
                        StatusPill.fromStatus('demo data'),
                      ],
                    ),
                    const SizedBox(height: ViolaSpace.s8),
                    Wrap(
                      spacing: ViolaSpace.s8,
                      runSpacing: ViolaSpace.s8,
                      children: _demoAccounts.map((a) {
                        return OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                            padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s8),
                          ),
                          onPressed: _loading
                              ? null
                              : () {
                                  setState(() {
                                    _userCtrl.text = a.$2;
                                    _passCtrl.text = a.$3;
                                    _errorMessage = null;
                                  });
                                },
                          child: Text(a.$1),
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
