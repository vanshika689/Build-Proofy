import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/design/app_theme.dart';
import '../../core/design/components.dart';
import '../../core/design/proof_seal.dart';
import '../../core/network/api_client.dart';
import '../../core/session/session.dart';
import '../../core/session/session_controller.dart';

class SplashScreen extends StatelessWidget {
  const SplashScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: Semantics(
        label: 'Build Proof is opening',
        child: ProofSeal(progress: 0.3, color: context.colors.primary),
      ),
    ),
  );
}

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key});

  static const _steps = [
    ('Say what done means', 'Set clear criteria for each task.'),
    ('Show your proof', 'Add screenshots, text, documents, links or commits.'),
    (
      'Get an honest answer',
      'Each criterion is checked, and you can appeal every result.',
    ),
  ];

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: PageBody(
        children: [
          const SizedBox(height: Spacing.lg),
          Align(
            alignment: Alignment.centerLeft,
            child: ProofSeal(
              progress: 1,
              color: context.verdicts.verified,
              mark: SealMark.check,
            ),
          ),
          const SizedBox(height: Spacing.lg),
          Text('Done means proven', style: context.text.displaySmall),
          const SizedBox(height: Spacing.md),
          for (final (title, text) in _steps)
            Padding(
              padding: const EdgeInsets.only(bottom: Spacing.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: context.text.titleMedium),
                  Muted(text),
                ],
              ),
            ),
          const SizedBox(height: Spacing.md),
          FilledButton(
            onPressed: () => context.push('/register'),
            child: const Text('Create account'),
          ),
          const SizedBox(height: Spacing.sm),
          OutlinedButton(
            onPressed: () => context.push('/sign-in'),
            child: const Text('Sign in'),
          ),
          const SizedBox(height: Spacing.sm),
          Wrap(
            alignment: WrapAlignment.center,
            children: [
              TextButton(
                onPressed: () => context.push('/privacy'),
                child: const Text('Privacy policy'),
              ),
              TextButton(
                onPressed: () => context.push('/server'),
                child: const Text('Service status'),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

String? _checkEmail(String? value) =>
    RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(value?.trim() ?? '')
    ? null
    : 'Enter an email address.';
String? _checkPassword(String? value) =>
    (value ?? '').length < 8 ? 'Use at least 8 characters.' : null;
String? _checkCode(String? value) =>
    RegExp(r'^\d{6,10}$').hasMatch(value?.trim() ?? '')
    ? null
    : 'Enter the whole code from the email.';

class _EmailField extends StatelessWidget {
  const _EmailField(this.controller);

  final TextEditingController controller;

  @override
  Widget build(BuildContext context) => TextFormField(
    controller: controller,
    decoration: const InputDecoration(labelText: 'Email'),
    keyboardType: TextInputType.emailAddress,
    autofillHints: const [AutofillHints.email],
    autocorrect: false,
    textInputAction: TextInputAction.next,
    validator: _checkEmail,
  );
}

class _PasswordField extends StatefulWidget {
  const _PasswordField(this.controller, {this.isNew = false});

  final TextEditingController controller;
  final bool isNew;

  @override
  State<_PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<_PasswordField> {
  bool _visible = false;

  @override
  Widget build(BuildContext context) => TextFormField(
    controller: widget.controller,
    obscureText: !_visible,
    enableSuggestions: false,
    autocorrect: false,
    autofillHints: [
      if (widget.isNew) AutofillHints.newPassword else AutofillHints.password,
    ],
    decoration: InputDecoration(
      labelText: widget.isNew ? 'New password' : 'Password',
      helperText: widget.isNew ? 'At least 8 characters' : null,
      suffixIcon: IconButton(
        tooltip: _visible ? 'Hide password' : 'Show password',
        icon: Icon(_visible ? Icons.visibility_off : Icons.visibility),
        onPressed: () => setState(() => _visible = !_visible),
      ),
    ),
    validator: widget.isNew
        ? _checkPassword
        : (value) => (value ?? '').isEmpty ? 'Enter your password.' : null,
  );
}

class _CodeField extends StatelessWidget {
  const _CodeField(this.controller);

  final TextEditingController controller;

  @override
  Widget build(BuildContext context) => TextFormField(
    controller: controller,
    decoration: const InputDecoration(labelText: 'Code from the email'),
    keyboardType: TextInputType.number,
    autofillHints: const [AutofillHints.oneTimeCode],
    inputFormatters: [
      FilteringTextInputFormatter.digitsOnly,
      LengthLimitingTextInputFormatter(10),
    ],
    validator: _checkCode,
  );
}

class _AuthPage extends StatelessWidget {
  const _AuthPage({
    required this.title,
    required this.formKey,
    required this.children,
    this.text,
  });

  final String title;
  final String? text;
  final GlobalKey<FormState> formKey;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(),
    body: Form(
      key: formKey,
      child: AutofillGroup(
        child: PageBody(
          children: [
            Text(title, style: context.text.displaySmall),
            if (text != null) ...[
              const SizedBox(height: Spacing.sm),
              Muted(text!),
            ],
            const SizedBox(height: Spacing.lg),
            for (final child in children) ...[
              child,
              const SizedBox(height: Spacing.md),
            ],
          ],
        ),
      ),
    ),
  );
}

class SignInScreen extends ConsumerStatefulWidget {
  const SignInScreen({super.key});

  @override
  ConsumerState<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends ConsumerState<SignInScreen> {
  final _form = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _signIn() async {
    if (!_form.currentState!.validate()) return;
    final email = _email.text.trim();
    try {
      await ref.read(sessionProvider.notifier).signIn(email, _password.text);
      TextInput.finishAutofillContext();
    } on ApiFailure catch (failure) {
      if (failure.code != 'email_not_confirmed') rethrow;
      await ref.read(authClientProvider).resendCode(email);
      if (mounted) unawaited(context.push('/confirm', extra: email));
    }
  }

  @override
  Widget build(BuildContext context) => _AuthPage(
    title: 'Sign in',
    formKey: _form,
    children: [
      _EmailField(_email),
      _PasswordField(_password),
      ActionButton(label: 'Sign in', onPressed: _signIn),
      TextButton(
        onPressed: () => context.push('/reset', extra: _email.text.trim()),
        child: const Text('Forgot password'),
      ),
      TextButton(
        onPressed: () => context.pushReplacement('/register'),
        child: const Text('Create an account'),
      ),
    ],
  );
}

class RegisterScreen extends ConsumerStatefulWidget {
  const RegisterScreen({super.key});

  @override
  ConsumerState<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends ConsumerState<RegisterScreen> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _accepted = false;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _register() async {
    if (!_form.currentState!.validate()) return;
    final email = _email.text.trim();
    await ref
        .read(authClientProvider)
        .register(
          email: email,
          password: _password.text,
          displayName: _name.text.trim(),
        );
    if (mounted) unawaited(context.push('/confirm', extra: email));
  }

  @override
  Widget build(BuildContext context) => _AuthPage(
    title: 'Create account',
    formKey: _form,
    children: [
      TextFormField(
        controller: _name,
        decoration: const InputDecoration(labelText: 'Name'),
        autofillHints: const [AutofillHints.name],
        textCapitalization: TextCapitalization.words,
        textInputAction: TextInputAction.next,
        maxLength: 80,
        validator: (value) =>
            (value ?? '').trim().isEmpty ? 'Enter a name.' : null,
      ),
      _EmailField(_email),
      _PasswordField(_password, isNew: true),
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        value: _accepted,
        onChanged: (value) => setState(() => _accepted = value ?? false),
        title: const Text('I am 16 or older and have read the privacy policy.'),
      ),
      TextButton(
        onPressed: () => context.push('/privacy'),
        child: const Text('Read the privacy policy'),
      ),
      ActionButton(
        label: 'Create account',
        enabled: _accepted,
        onPressed: _register,
      ),
    ],
  );
}

class ConfirmEmailScreen extends ConsumerStatefulWidget {
  const ConfirmEmailScreen({super.key, required this.email});

  final String email;

  @override
  ConsumerState<ConfirmEmailScreen> createState() => _ConfirmEmailScreenState();
}

class _ConfirmEmailScreenState extends ConsumerState<ConfirmEmailScreen> {
  final _form = GlobalKey<FormState>();
  final _code = TextEditingController();

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _AuthPage(
    title: 'Check your email',
    text:
        'If ${widget.email} can be registered, a code was sent to it. '
        'Nothing arrived? Look in the spam folder, or sign in if you already '
        'have an account.',
    formKey: _form,
    children: [
      _CodeField(_code),
      ActionButton(
        label: 'Confirm',
        onPressed: () async {
          if (!_form.currentState!.validate()) return;
          await ref
              .read(sessionProvider.notifier)
              .confirmEmail(widget.email, _code.text);
        },
      ),
      ResendButton(
        onPressed: () => ref.read(authClientProvider).resendCode(widget.email),
      ),
    ],
  );
}

// Waits a minute between emails, like the sign-in service
class ResendButton extends StatefulWidget {
  const ResendButton({super.key, required this.onPressed});

  final Future<void> Function() onPressed;

  @override
  State<ResendButton> createState() => _ResendButtonState();
}

class _ResendButtonState extends State<ResendButton> {
  Timer? _timer;
  int _left = 0;

  @override
  void initState() {
    super.initState();
    _wait();
  }

  void _wait() {
    _left = 60;
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      setState(() => _left--);
      if (_left <= 0) timer.cancel();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: _left > 0
        ? null
        : () async {
            setState(_wait);
            try {
              await widget.onPressed();
              if (context.mounted) showMessage(context, 'A new code was sent.');
            } on ApiFailure catch (failure) {
              if (context.mounted) showMessage(context, failure.message);
            }
          },
    child: Text(_left > 0 ? 'Send again in $_left s' : 'Send again'),
  );
}

class ResetPasswordScreen extends ConsumerStatefulWidget {
  const ResetPasswordScreen({super.key, required this.email});

  final String email;

  @override
  ConsumerState<ResetPasswordScreen> createState() =>
      _ResetPasswordScreenState();
}

class _ResetPasswordScreenState extends ConsumerState<ResetPasswordScreen> {
  final _form = GlobalKey<FormState>();
  late final _email = TextEditingController(text: widget.email);
  final _code = TextEditingController();
  final _password = TextEditingController();
  bool _sent = false;
  // The code works once, so its result is kept if the password is refused
  Session? _recovery;

  @override
  void dispose() {
    _email.dispose();
    _code.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _request() async {
    if (!_form.currentState!.validate()) return;
    await ref.read(authClientProvider).requestReset(_email.text.trim());
    setState(() => _sent = true);
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final recovery = _recovery ??= await ref
        .read(authClientProvider)
        .confirmReset(_email.text.trim(), _code.text);
    if (!mounted) return;
    setState(() {});
    await ref
        .read(sessionProvider.notifier)
        .resetPassword(recovery, _password.text);
  }

  @override
  Widget build(BuildContext context) => _AuthPage(
    title: 'Reset password',
    text: _sent
        ? 'If an account exists for ${_email.text.trim()}, a code was '
              'sent to it.'
        : 'A code will be sent to your email address.',
    formKey: _form,
    children: _sent
        ? [
            if (_recovery == null) _CodeField(_code),
            _PasswordField(_password, isNew: true),
            ActionButton(label: 'Save password', onPressed: _save),
            if (_recovery == null)
              ResendButton(
                onPressed: () => ref
                    .read(authClientProvider)
                    .requestReset(_email.text.trim()),
              ),
          ]
        : [
            _EmailField(_email),
            ActionButton(label: 'Send code', onPressed: _request),
          ],
  );
}
