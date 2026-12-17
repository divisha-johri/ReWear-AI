// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'models/user_profile.dart';
import 'services/api_client.dart';
import 'services/auth_session_service.dart';
import 'theme/app_colors.dart';
import 'theme/app_theme.dart';
import 'widgets/ui_feedback.dart';

/// Login and Signup screen wired to FastAPI `/auth/login`, `/auth/register`,
/// and `/auth/me`, with an option to continue in local offline mode.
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
    return Scaffold(
      backgroundColor: AppColors.cream,
      appBar: AppBar(
        title: Text(_isSignUp ? 'Create Account' : 'Sign In'),
      ),
      body: SafeArea(
        child: ResponsiveBody(
          maxWidth: 500,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Form(
              key: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.all(22),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [AppColors.forest, AppColors.forestDeep],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      borderRadius: BorderRadius.circular(22),
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.forest.withValues(alpha: 0.2),
                          blurRadius: 16,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Icon(
                            Icons.eco_outlined,
                            color: AppColors.cream,
                            size: 26,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          _isSignUp
                              ? 'Join ReWear AI'
                              : 'Welcome back to ReWear AI',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 23,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          _isSignUp
                              ? 'Create an account to sync your digital wardrobe, outfits, and sustainability insights.'
                              : 'Sign in to sync your digital wardrobe and wear logs with the ReWear cloud.',
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 13,
                            height: 1.4,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),

                  EditorialCard(
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: ChoiceChip(
                                label: const Center(child: Text('Sign In')),
                                selected: !_isSignUp,
                                selectedColor: AppColors.beige,
                                onSelected: (_) => _switchMode(false),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: ChoiceChip(
                                label:
                                    const Center(child: Text('Create Account')),
                                selected: _isSignUp,
                                selectedColor: AppColors.beige,
                                onSelected: (_) => _switchMode(true),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),

                        if (_isSignUp) ...[
                          TextFormField(
                            controller: _nameController,
                            textInputAction: TextInputAction.next,
                            maxLength: 120,
                            decoration: const InputDecoration(
                              labelText: 'Full name (optional)',
                              prefixIcon: Icon(Icons.person_outline),
                              counterText: '',
                            ),
                          ),
                          const SizedBox(height: 14),
                        ],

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
                        const SizedBox(height: 18),

                        if (_errorMessage != null) ...[
                          AppStatusBanner(
                            kind: FeedbackKind.error,
                            message: _errorMessage!,
                          ),
                          const SizedBox(height: 16),
                        ],

                        ElevatedButton(
                          onPressed: _isSubmitting ? null : _submit,
                          child: _isSubmitting
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : Text(_isSignUp ? 'Create Account' : 'Sign In'),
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
    );
  }
}
