import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show AuthException, PostgrestException;

import '../routes.dart';
import '../services/auth_service.dart';
import '../technician_preview.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';

class SignInScreen extends StatefulWidget {
  const SignInScreen({super.key});

  @override
  State<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends State<SignInScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _passwordFocus = FocusNode();

  bool _hide = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  void _clearError(String _) {
    if (_error != null) {
      setState(() => _error = null);
    }
  }

  void _fillEmail(String email) {
    if (_busy) return;

    setState(() {
      _email.text = email;
      _password.clear();
      _error = null;
    });

    _passwordFocus.requestFocus();
  }

  Future<void> _signIn() async {
    if (_busy) return;

    final email = _email.text.trim().toLowerCase();
    final password = _password.text;

    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
      setState(() {
        _error = 'Enter a valid university email.';
      });
      return;
    }

    if (password.isEmpty) {
      setState(() {
        _error = 'Enter your password.';
      });
      return;
    }

    FocusScope.of(context).unfocus();

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      final user = await AuthService.signIn(email, password: password);

      if (!mounted) return;

      if (user.role == UserRole.technician) {
        Navigator.of(context).pushAndRemoveUntil<void>(
          MaterialPageRoute<void>(
            builder: (_) =>
                TechnicianPreview(initialTechnicianId: user.technicianId!),
          ),
          (route) => false,
        );
      } else {
        Navigator.of(context).pushNamedAndRemoveUntil(
          user.role == UserRole.management
              ? AppRoutes.management
              : AppRoutes.home,
          (route) => false,
        );
      }
    } on AuthException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } on PostgrestException catch (error) {
      debugPrint('Account profile request failed: ${error.message}');

      if (mounted) {
        setState(() {
          _error =
              'Your account profile could not be loaded. '
              'Please try again or contact the coordinator.';
        });
      }
    } on StateError catch (error) {
      if (mounted) {
        setState(() => _error = error.message.toString());
      }
    } catch (error) {
      debugPrint('Sign-in failed: $error');

      if (mounted) {
        setState(() {
          _error =
              'Unable to connect. '
              'Check your internet connection and try again.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: ListView(
        padding: EdgeInsets.zero,
        children: [
          HeroHeader(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 44),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Logo(light: true),
                    IconButton(
                      tooltip: 'Settings',
                      onPressed: _busy
                          ? null
                          : () => Navigator.pushNamed(
                              context,
                              AppRoutes.settings,
                            ),
                      icon: const Icon(
                        Icons.settings_outlined,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 56),
                const Text(
                  'Welcome back',
                  style: TextStyle(color: Color(0xCCFFFFFF), fontSize: 14),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Sign in to MYREPAIR',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Report. Track. Fix. Keep our campus running.',
                  style: TextStyle(color: Color(0xCCFFFFFF), fontSize: 13),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const FieldLabel('University email'),
                TextField(
                  key: const ValueKey('login-email'),
                  controller: _email,
                  enabled: !_busy,
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: TextInputAction.next,
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: _clearError,
                  onSubmitted: (_) {
                    _passwordFocus.requestFocus();
                  },
                  decoration: const InputDecoration(
                    hintText: 'name@university.edu',
                    prefixIcon: Icon(Icons.mail_outline_rounded, size: 20),
                  ),
                ),
                const FieldLabel('Password'),
                TextField(
                  key: const ValueKey('login-password'),
                  controller: _password,
                  focusNode: _passwordFocus,
                  enabled: !_busy,
                  obscureText: _hide,
                  textInputAction: TextInputAction.done,
                  onChanged: _clearError,
                  onSubmitted: (_) => _signIn(),
                  decoration: InputDecoration(
                    hintText: 'Enter your password',
                    prefixIcon: const Icon(
                      Icons.lock_outline_rounded,
                      size: 20,
                    ),
                    suffixIcon: IconButton(
                      tooltip: _hide ? 'Show password' : 'Hide password',
                      onPressed: () {
                        setState(() => _hide = !_hide);
                      },
                      icon: Icon(
                        _hide
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                        size: 20,
                      ),
                    ),
                  ),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: _busy
                        ? null
                        : () {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Contact the coordinator for help '
                                  'resetting your account password.',
                                ),
                              ),
                            );
                          },
                    child: const Text('Forgot password?'),
                  ),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _busy ? null : _signIn,
                    icon: _busy
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.login_rounded),
                    label: Text(_busy ? 'Signing in...' : 'Sign in'),
                  ),
                ),
                const SizedBox(height: 22),
                const Text(
                  'Test accounts (tap to fill email)',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: TarumtColors.muted,
                  ),
                ),
                const SizedBox(height: 8),
                AppCard(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Column(
                    children: [
                      _AccountRow(
                        icon: Icons.person_outline_rounded,
                        label: 'Student / reporter',
                        email: 'student@student.tarc.edu.my',
                        onTap: _busy
                            ? null
                            : () => _fillEmail('student@student.tarc.edu.my'),
                      ),
                      const Divider(height: 1),
                      _AccountRow(
                        icon: Icons.admin_panel_settings_outlined,
                        label: 'Management',
                        email: 'management@tarc.edu.my',
                        onTap: _busy
                            ? null
                            : () => _fillEmail('management@tarc.edu.my'),
                      ),
                      const Divider(height: 1),
                      _AccountRow(
                        icon: Icons.engineering_outlined,
                        label: 'Technician / Aina',
                        email: 'aina@tarc.edu.my',
                        onTap: _busy
                            ? null
                            : () => _fillEmail('aina@tarc.edu.my'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _AccountRow extends StatelessWidget {
  const _AccountRow({
    required this.icon,
    required this.label,
    required this.email,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final String email;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            IconBadge(icon, size: 34),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    email,
                    style: const TextStyle(
                      fontSize: 11,
                      color: TarumtColors.muted,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(
              Icons.north_west_rounded,
              size: 14,
              color: TarumtColors.muted,
            ),
          ],
        ),
      ),
    );
  }
}
