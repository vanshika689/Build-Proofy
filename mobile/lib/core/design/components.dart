import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../data/documents.dart';
import '../data/task_models.dart';
import '../data/task_store.dart';
import '../format.dart';
import '../network/api_client.dart';
import 'app_theme.dart';
import 'proof_seal.dart';

// The sign-in service answers with codes only
const _signInMessages = {
  'invalid_credentials': 'The email address or password is not correct.',
  'email_not_confirmed': 'Confirm your email address first.',
  'otp_expired': 'This code is wrong or has expired. Request a new one.',
  'weak_password': 'Choose a longer password with letters and numbers.',
  'same_password': 'Choose a password you have not used before.',
  'validation_failed': 'Check the email address.',
  'email_address_invalid': 'Check the email address.',
  'signup_disabled': 'New accounts are closed at the moment.',
  'over_email_send_rate_limit':
      'Too many emails were requested. Try again in an hour.',
};

extension FailureText on ApiFailure {
  String get message =>
      serverMessage ??
      _signInMessages[code] ??
      switch (kind) {
        ApiFailureKind.noInternet => 'You are offline. Try again later.',
        ApiFailureKind.noResponse =>
          'The server is not answering yet. It may be starting up.',
        ApiFailureKind.insecureConnection =>
          'A secure connection could not be made.',
        ApiFailureKind.rateLimited => 'Too many requests. Wait a minute.',
        ApiFailureKind.rejected => 'The server refused this request.',
        ApiFailureKind.serverError =>
          'The service has a problem. Please try again.',
        ApiFailureKind.cancelled => 'This was cancelled.',
      };
}

void showMessage(BuildContext context, String text) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}

Future<bool> confirm(
  BuildContext context, {
  required String title,
  required String text,
  required String action,
  bool destructive = false,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: destructive
                ? FilledButton.styleFrom(
                    backgroundColor: context.colors.error,
                    foregroundColor: context.colors.onError,
                  )
                : null,
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

// Scrolling page content with a comfortable width on tablets
class PageBody extends StatelessWidget {
  const PageBody({
    super.key,
    required this.children,
    this.onRefresh,
    this.isForm = false,
  });

  final List<Widget> children;
  // Form fields must stay alive, otherwise hidden ones are not validated
  final bool isForm;
  final Future<void> Function()? onRefresh;

  @override
  Widget build(BuildContext context) {
    final padding = EdgeInsets.fromLTRB(
      Spacing.page,
      Spacing.sm,
      Spacing.page,
      Spacing.xl + MediaQuery.paddingOf(context).bottom,
    );
    final list = isForm
        ? SingleChildScrollView(
            padding: padding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          )
        : ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: padding,
            children: children,
          );
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680),
        child: onRefresh == null
            ? list
            : RefreshIndicator(onRefresh: onRefresh!, child: list),
      ),
    );
  }
}

// A quiet box, used sparingly for the one thing that needs attention
class Panel extends StatelessWidget {
  const Panel({super.key, required this.child, this.onTap, this.color});

  final Widget child;
  final VoidCallback? onTap;
  // Marks panels that need attention
  final Color? color;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: Spacing.sm + 4),
    child: Material(
      color: context.colors.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(4),
        side: BorderSide(color: color ?? context.rule),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            Spacing.md + 2,
            Spacing.md,
            Spacing.md + 2,
            Spacing.md,
          ),
          child: child,
        ),
      ),
    ),
  );
}

// A serif heading over a line in ink, with a count or one action on the right
class SectionTitle extends StatelessWidget {
  const SectionTitle(
    this.text, {
    super.key,
    this.action,
    this.onAction,
    this.note,
  });

  final String text;
  final String? action;
  final VoidCallback? onAction;
  // Quiet text on the right, such as a count
  final String? note;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: Spacing.lg, bottom: Spacing.xs),
    child: DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: context.ink)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 40),
        child: LayoutBuilder(
          builder: (context, box) {
            // The title takes the free space; the link keeps to the right
            // and wraps rather than pushing the row past the edge
            final trailing = BoxConstraints(maxWidth: box.maxWidth * 0.45);
            return Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Semantics(
                      header: true,
                      child: Text(text, style: context.text.titleLarge),
                    ),
                  ),
                ),
                if (action != null)
                  ConstrainedBox(
                    constraints: trailing,
                    child: TextButton(
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        textStyle: context.text.bodyMedium?.copyWith(
                          fontVariations: const [FontVariation.weight(650)],
                        ),
                      ),
                      onPressed: onAction,
                      child: Text(action!, textAlign: TextAlign.end),
                    ),
                  )
                else if (note != null)
                  ConstrainedBox(
                    constraints: trailing,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        note!,
                        textAlign: TextAlign.end,
                        style: context.text.bodySmall?.copyWith(
                          color: context.colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    ),
  );
}

class Muted extends StatelessWidget {
  const Muted(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: context.text.bodyMedium?.copyWith(
      color: context.colors.onSurfaceVariant,
    ),
  );
}

class LabeledValue extends StatelessWidget {
  const LabeledValue(this.label, this.value, {super.key});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: Spacing.xs),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: Spacing.md,
        children: [
          Text(label, style: context.text.bodyLarge),
          Text(value, style: context.text.labelMedium),
        ],
      ),
    ),
  );
}

// Empty, error and loading states share one quiet layout: an italic serif line,
// a sentence, and at most one action
class StateNotice extends StatelessWidget {
  const StateNotice({
    super.key,
    required this.title,
    required this.text,
    this.action,
    this.onAction,
    this.mark = SealMark.none,
  });

  final String title;
  final String text;
  final String? action;
  final VoidCallback? onAction;
  // Kept for callers; the editorial layout has no picture
  final SealMark mark;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: Spacing.xl),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: context.text.headlineSmall?.copyWith(
            fontStyle: FontStyle.italic,
          ),
        ),
        const SizedBox(height: Spacing.sm),
        Text(
          text,
          style: context.text.bodyLarge?.copyWith(
            color: context.colors.onSurfaceVariant,
          ),
        ),
        if (action != null) ...[
          const SizedBox(height: Spacing.md + 4),
          OutlinedButton(onPressed: onAction, child: Text(action!)),
        ],
      ],
    ),
  );
}

class LoadingNotice extends StatelessWidget {
  const LoadingNotice({super.key, this.label = 'Loading'});

  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(Spacing.xl),
    child: Center(child: CircularProgressIndicator(semanticsLabel: label)),
  );
}

// Shows a server document with its loading, offline and error states
class DocumentView extends ConsumerWidget {
  const DocumentView({super.key, required this.path, required this.builder});

  final String path;
  final List<Widget> Function(BuildContext context, Json data) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final document = ref.watch(documentProvider(path));
    Future<void> refresh() =>
        ref.read(documentProvider(path).notifier).refresh();
    final data = document.data;
    return PageBody(
      onRefresh: refresh,
      children: [
        if (data == null)
          document.failure == null
              ? const LoadingNotice()
              : StateNotice(
                  title: 'Not available',
                  text: document.failure!.message,
                  action: document.loading ? null : 'Try again',
                  onAction: refresh,
                  mark: SealMark.gap,
                )
        else ...[
          StaleNotice(document: document),
          ...builder(context, data),
        ],
      ],
    );
  }
}

class StaleNotice extends StatelessWidget {
  const StaleNotice({super.key, required this.document});

  final RemoteDocument document;

  @override
  Widget build(BuildContext context) {
    final saved = document.savedAt;
    if (document.failure == null || saved == null) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: Spacing.md),
      child: Muted('Saved copy from ${formatMoment(saved)}.'),
    );
  }
}

// Runs one action at a time and shows why it failed
class ActionButton extends StatefulWidget {
  const ActionButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.outlined = false,
    this.enabled = true,
  });

  final String label;
  final Future<void> Function() onPressed;
  final bool outlined;
  final bool enabled;

  @override
  State<ActionButton> createState() => _ActionButtonState();
}

class _ActionButtonState extends State<ActionButton> {
  bool _busy = false;

  Future<void> _run() async {
    setState(() => _busy = true);
    try {
      await widget.onPressed();
    } on ApiFailure catch (failure) {
      if (mounted) showMessage(context, failure.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final onPressed = _busy || !widget.enabled ? null : _run;
    final child = _busy
        ? SizedBox.square(
            dimension: 20,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              semanticsLabel: '${widget.label}, working',
            ),
          )
        : Text(widget.label, textAlign: TextAlign.center);
    return widget.outlined
        ? OutlinedButton(onPressed: onPressed, child: child)
        : FilledButton(onPressed: onPressed, child: child);
  }
}

Color statusColor(BuildContext context, TaskStatus status) => switch (status) {
  TaskStatus.completed => context.verdicts.verified,
  TaskStatus.rejected => context.verdicts.rejected,
  _ => context.colors.onSurfaceVariant,
};

Color outcomeColor(BuildContext context, String outcome) => switch (outcome) {
  'accepted' || 'passed' => context.verdicts.verified,
  'rejected' || 'failed' => context.verdicts.rejected,
  'infrastructure_error' => context.colors.onSurfaceVariant,
  _ => context.verdicts.uncertain,
};

// A short fact in a meta line. Colour only when it carries meaning
class Tag extends StatelessWidget {
  const Tag(this.text, {super.key, required this.color, this.icon});

  final String text;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (icon != null) ...[
        Icon(icon, size: 15, color: color),
        const SizedBox(width: Spacing.xs),
      ],
      Flexible(
        child: Text(
          text,
          style: context.text.bodyMedium?.copyWith(color: color, height: 1.3),
        ),
      ),
    ],
  );
}

// Facts about a task in one muted line, separated by middle dots
class MetaLine extends StatelessWidget {
  const MetaLine(this.parts, {super.key});

  final List<Widget> parts;

  @override
  Widget build(BuildContext context) {
    final dot = Text(
      '·',
      style: context.text.bodyMedium?.copyWith(color: context.faint),
    );
    return Wrap(
      spacing: 6,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final (index, part) in parts.indexed) ...[
          if (index > 0) dot,
          part,
        ],
      ],
    );
  }
}

// A button in ink, for the main action that is not about proof
class InkButton extends StatelessWidget {
  const InkButton({super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => FilledButton(
    style: FilledButton.styleFrom(
      backgroundColor: context.colors.secondary,
      foregroundColor: context.colors.onSecondary,
    ),
    onPressed: onPressed,
    child: Text(label),
  );
}
