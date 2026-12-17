// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'models/user_profile.dart';
import 'services/api_client.dart';
import 'services/auth_session_service.dart';
import 'theme/app_colors.dart';
import 'theme/app_theme.dart';
import 'theme/app_typography.dart';
import 'widgets/rewear_components.dart';
import 'widgets/ui_feedback.dart';

/// Luxury editorial Login and Signup screen wired to FastAPI `/auth/*`.
class AuthPage extends StatefulWidget {
  final ApiClient? apiClient;
  final bool initialIsSignUp;

  const AuthPage({
    super.key,
    this.apiClient,
    this.initialIsSignUp = false,
  });

  @override
  State<AuthPage> createState() => _AuthPageState();
}

class _AuthPageState extends State<AuthPage> {
  static final RegExp _emailRegex = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();

  late final ApiClient _apiClient;
  late final bool _ownsApiClient;
  late bool _isSignUp;

  bool _obscurePassword = true;
  bool _isSubmitting = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _isSignUp = widget.initialIsSignUp;
    if (widget.apiClient != null) {
      _apiClient = widget.apiClient!;
      _ownsApiClient = false;
    } else {
      _apiClient = ApiClient(useMock: false);
      _ownsApiClient = true;
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    if (_ownsApiClient) {
      _apiClient.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (_isSubmitting) return;
    final form = _formKey.currentState;
    if (form == null || !form.validate()) return;

    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
    });

    try {
      final email = _emailController.text.trim();
      final password = _passwordController.text;

      final UserProfile user = _isSignUp
          ? await AuthSessionService.registerAndLogin(
              apiClient: _apiClient,
              email: email,
              password: password,
              fullName: _nameController.text.trim(),
            )
          : await AuthSessionService.login(
              apiClient: _apiClient,
              email: email,
              password: password,
            );

      if (!mounted) return;
      Navigator.pop(context, user);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.message;
        _isSubmitting = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage =
            'Could not reach the ReWear server (${_apiClient.baseUrl}). '
            'Check your backend connection or continue offline.';
        _isSubmitting = false;
      });
    }
  }

  void _switchMode(bool signUp) {
    if (_isSubmitting || _isSignUp == signUp) return;
    setState(() {
      _isSignUp = signUp;
      _errorMessage = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return SafeSplashScope(
      child: Scaffold(
        backgroundColor: AppColors.warmIvory,
        appBar: AppBar(
          title: Text(_isSignUp ? 'Create Account' : 'Sign In'),
        ),
        body: SafeArea(
          child: ResponsiveBody(
            maxWidth: 520,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    EditorialCard(
                      padding: const EdgeInsets.all(14),
                      borderRadius: 20,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const EditorialPhotoCard(
                            assetPath: 'assets/images/hero_editorial.jpg',
                            height: 150,
                            borderRadius: 14,
                          ),
                          const SizedBox(height: 16),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'REWEAR ATELIER',
                                  style: AppTypography.label(
                                    color: AppColors.olive,
                                    letterSpacing: 1.4,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  _isSignUp
                                      ? 'Join ReWear AI'
                                      : 'Welcome back to ReWear AI',
                                  style: AppTypography.mainHeading(
                                    color: AppColors.charcoal,
                                    fontSize: 28,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  _isSignUp
                                      ? 'Create an account to sync your digital wardrobe, outfits, and wear analytics.'
                                      : 'Sign in to sync your digital wardrobe and wear logs with the ReWear cloud.',
                                  style: AppTypography.body(
                                    color: AppColors.mutedText,
                                    fontSize: 13.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),

                    EditorialCard(
                      padding: const EdgeInsets.all(20),
                      borderRadius: 20,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              color: AppColors.warmIvory,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: AppColors.border),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: _modeTab(
                                    label: 'Sign In',
                                    selected: !_isSignUp,
                                    onTap: () => _switchMode(false),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: _modeTab(
                                    label: 'Create Account',
                                    selected: _isSignUp,
                                    onTap: () => _switchMode(true),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 20),

                          AnimatedSize(
                            duration: const Duration(milliseconds: 200),
                            curve: Curves.easeOutCubic,
                            child: _isSignUp
                                ? Padding(
                                    padding: const EdgeInsets.only(bottom: 14),
                                    child: TextFormField(
                                      controller: _nameController,
                                      textInputAction: TextInputAction.next,
                                      maxLength: 120,
                                      decoration: const InputDecoration(
                                        labelText: 'Full name (optional)',
                                        prefixIcon: Icon(Icons.person_outline),
                                        counterText: '',
                                      ),
                                    ),
                                  )
                                : const SizedBox.shrink(),
                          ),

                          TextFormField(
                            controller: _emailController,
                            keyboardType: TextInputType.emailAddress,
                            textInputAction: TextInputAction.next,
                            autocorrect: false,
                            decoration: const InputDecoration(
                              labelText: 'Email address',
                              hintText: 'you@example.com',
                              prefixIcon: Icon(Icons.email_outlined),
                            ),
                            validator: (value) {
                              final email = (value ?? '').trim();
                              if (email.isEmpty) {
                                return 'Please enter your email address.';
                              }
                              if (!_emailRegex.hasMatch(email)) {
                                return 'Enter a valid email address.';
                              }
                              return null;
                            },
                          ),
                          const SizedBox(height: 14),

                          TextFormField(
                            controller: _passwordController,
                            obscureText: _obscurePassword,
                            textInputAction: TextInputAction.done,
                            onFieldSubmitted: (_) => _submit(),
                            decoration: InputDecoration(
                              labelText: 'Password',
                              hintText:
                                  _isSignUp ? 'At least 8 characters' : null,
                              prefixIcon: const Icon(Icons.lock_outline),
                              suffixIcon: IconButton(
                                onPressed: () {
                                  setState(
                                    () => _obscurePassword = !_obscurePassword,
                                  );
                                },
                                icon: Icon(
                                  _obscurePassword
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                ),
                                tooltip: _obscurePassword
                                    ? 'Show password'
                                    : 'Hide password',
                              ),
                            ),
                            validator: (value) {
                              final password = value ?? '';
                              if (password.isEmpty) {
                                return 'Please enter your password.';
                              }
                              if (_isSignUp && password.length < 8) {
                                return 'Password must be at least 8 characters.';
                              }
                              return null;
                            },
                          ),
                          const SizedBox(height: 20),

                          if (_errorMessage != null) ...[
                            AppStatusBanner(
                              kind: FeedbackKind.error,
                              message: _errorMessage!,
                            ),
                            const SizedBox(height: 16),
                          ],

                          LuxuryPrimaryButton(
                            label: _isSignUp ? 'Create Account' : 'Sign In',
                            loading: _isSubmitting,
                            onPressed: _submit,
                          ),
                          const SizedBox(height: 10),
                          TextButton.icon(
                            onPressed: _isSubmitting
                                ? null
                                : () => Navigator.pop(context),
                            icon: const Icon(
                              Icons.offline_bolt_outlined,
                              size: 18,
                            ),
                            label: const Text('Continue in Offline Mode'),
                          ),
                        ],
                      ),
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

  Widget _modeTab({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(vertical: 11),
        decoration: BoxDecoration(
          color: selected ? AppColors.white : Colors.transparent,
          borderRadius: BorderRadius.circular(11),
          boxShadow: selected
              ? const [
                  BoxShadow(
                    color: AppColors.shadowSoft,
                    blurRadius: 8,
                    offset: Offset(0, 2),
                  ),
                ]
              : null,
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: AppTypography.button(
            color: selected ? AppColors.deepForest : AppColors.mutedText,
            fontSize: 13.5,
          ),
        ),
      ),
    );
  }
}
