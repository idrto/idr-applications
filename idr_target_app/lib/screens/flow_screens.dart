import 'package:material_ui/material_ui.dart';
import 'package:idr_target/idr_target.dart';

import '../target/target_controller.dart';
import '../ui/index.dart';
import '../widgets/common.dart';
import 'ca_backup_screens.dart';

const _steps = ['Sign in', 'Mode', 'Activation', 'Register'];

class SplashScreen extends StatelessWidget {
  const SplashScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      backgroundColor: IdrColors.bg,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            IdrLogo(size: 56),
            SizedBox(height: 20),
            SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ],
        ),
      ),
    );
  }
}

/// Offers only the sign-in methods the Auth server advertises AND the SDK can
/// run today (`IdrLoginOptions.actionableProviders`: Google).
class SignInScreen extends StatelessWidget {
  const SignInScreen({super.key, required this.controller});

  final TargetController controller;

  @override
  Widget build(BuildContext context) {
    final options = controller.loginOptions;
    final providers = options?.actionableProviders ?? const [];
    final names = [for (final p in providers) _providerName(p)].join(' or ');
    return FlowScaffold(
      controller: controller,
      title: 'Welcome to IDR',
      subtitle:
          'Connect your devices and securely access your services from anywhere.',
      steps: _steps,
      step: 0,
      maxWidth: 420,
      centered: true,
      leading: Container(
        width: 56,
        height: 56,
        decoration: BoxDecoration(
          color: IdrColors.blue50,
          borderRadius: BorderRadius.circular(IdrRadius.xl),
        ),
        child: const Icon(
          Icons.account_tree_outlined,
          color: IdrColors.accent,
          size: 26,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 8),
          if (controller.loginOptionsError != null)
            IdrAlert(
              tone: IdrTone.error,
              title: 'Cannot reach the sign-in service',
              message: controller.loginOptionsError,
              actions: IdrButton(
                label: 'Retry',
                size: IdrButtonSize.sm,
                onPressed: () => controller.loadLoginOptions(force: true),
              ),
            )
          else if (options == null)
            const Center(child: CircularProgressIndicator(strokeWidth: 2))
          else if (providers.isEmpty)
            IdrAlert(
              tone: IdrTone.warning,
              title: 'No sign-in method available',
              message:
                  'The server offers no sign-in method this app can run yet.',
              actions: IdrButton(
                label: 'Retry',
                size: IdrButtonSize.sm,
                onPressed: () => controller.loadLoginOptions(force: true),
              ),
            )
          else
            IdrCard(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Sign in to get started',
                    textAlign: TextAlign.center,
                    style: IdrText.display(size: 17),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Use your $names account to continue.',
                    textAlign: TextAlign.center,
                    style: IdrText.body(size: 13, color: IdrColors.zinc500),
                  ),
                  const SizedBox(height: 20),
                  for (final (i, p) in providers.indexed) ...[
                    if (i > 0) const SizedBox(height: 8),
                    IdrButton(
                      label: 'Continue with ${_providerName(p)}',
                      // Google's mark needs a light button (brand rules).
                      leading: p == IdrAuthProvider.google
                          ? const GoogleLogo()
                          : null,
                      variant: IdrButtonVariant.secondary,
                      size: IdrButtonSize.lg,
                      expand: true,
                      loading: controller.busy,
                      onPressed: controller.busy ? null : controller.signIn,
                    ),
                  ],
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(
                        Icons.verified_user_outlined,
                        size: 14,
                        color: IdrColors.zinc500,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          controller.busy
                              ? 'Finish signing in in your browser, then return here.'
                              : 'Secure sign-in',
                          textAlign: TextAlign.center,
                          style: IdrText.body(size: 12, color: IdrColors.zinc500),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          const SizedBox(height: 20),
          // Signing in for the first time creates the account.
          Text(
            'By continuing, you agree to the IDR Terms of Service and Privacy Policy.',
            textAlign: TextAlign.center,
            style: IdrText.body(
              size: 12,
              color: IdrColors.zinc400,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }

  static String _providerName(IdrAuthProvider p) => switch (p) {
    IdrAuthProvider.google => 'Google',
    IdrAuthProvider.microsoft => 'Microsoft',
    IdrAuthProvider.apple => 'Apple',
  };
}

/// Step 2, Mode: pick Personal / Enterprise / Service Provider (one
/// Continue). Personal goes straight on; the other two first create or join
/// their entity (billing organization) on a second view, still step 2.
/// Activation is skipped when the account or entity is already covered.
class ModeScreen extends StatefulWidget {
  const ModeScreen({super.key, required this.controller});

  final TargetController controller;

  @override
  State<ModeScreen> createState() => _ModeScreenState();
}

const _modeCards = {
  IdrBusinessPlan.personal: (
    Icons.devices_outlined,
    'Connect and securely access your own devices.',
    r'$10 / year',
  ),
  IdrBusinessPlan.enterprise: (
    Icons.apartment_outlined,
    'Manage devices and access across your organization.',
    r'From $50 / year',
  ),
  IdrBusinessPlan.serviceProvider: (
    Icons.dns_outlined,
    'Provide secure access to services for your customers.',
    'Per Target seat',
  ),
};

class _ModeScreenState extends State<ModeScreen> {
  late IdrBusinessPlan _plan = widget.controller.plan ?? IdrBusinessPlan.personal;

  /// Set after Continue on Enterprise / Service Provider: shows entity setup.
  IdrBusinessPlan? _entityFor;

  TargetController get c => widget.controller;

  Future<void> _continue() async {
    if (_plan == IdrBusinessPlan.personal) {
      await c.setupPersonal();
    } else {
      setState(() => _entityFor = _plan);
    }
  }

  @override
  Widget build(BuildContext context) {
    final entity = _entityFor;
    if (entity != null) {
      return _EntitySetup(
        controller: c,
        plan: entity,
        onBack: () => setState(() => _entityFor = null),
      );
    }
    return FlowScaffold(
      controller: c,
      title: 'How will you use IDR?',
      subtitle: 'Select a mode to get started.',
      steps: _steps,
      step: 1,
      maxWidth: 760,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, e) in _modeCards.entries.indexed) ...[
                  if (i > 0) const SizedBox(width: 12),
                  Expanded(
                    child: _ModeCard(
                      icon: e.value.$1,
                      title: e.key.title,
                      body: e.value.$2,
                      price: e.value.$3,
                      selected: _plan == e.key,
                      onTap: c.busy ? null : () => setState(() => _plan = e.key),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 24),
          IdrButton(
            label: 'Continue',
            variant: IdrButtonVariant.primary,
            size: IdrButtonSize.lg,
            expand: true,
            loading: c.busy,
            onPressed: c.busy ? null : _continue,
          ),
          const SizedBox(height: 8),
          Text(
            'You can change your selection before registering.',
            textAlign: TextAlign.center,
            style: IdrText.body(size: 12, color: IdrColors.zinc500),
          ),
          const SizedBox(height: 16),
          const Divider(height: 1, color: IdrColors.zinc200),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: IdrButton(
              label: 'Sign out',
              variant: IdrButtonVariant.ghost,
              size: IdrButtonSize.sm,
              onPressed: c.busy ? null : c.signOut,
            ),
          ),
        ],
      ),
    );
  }
}

/// Radio dot: accent ring + dot when selected, grey ring otherwise.
class _RadioDot extends StatelessWidget {
  const _RadioDot({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 16,
      height: 16,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: selected ? IdrColors.accent : IdrColors.zinc300,
          width: selected ? 5 : 1.5,
        ),
      ),
    );
  }
}

/// Shared look of a selectable option: white, zinc200 border; selected is
/// blue50 with an accent border.
class _Selectable extends StatelessWidget {
  const _Selectable({
    required this.selected,
    required this.onTap,
    required this.child,
  });

  final bool selected;
  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(IdrRadius.xl);
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? IdrColors.blue50 : IdrColors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(
            color: selected ? IdrColors.accent : IdrColors.zinc200,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: child,
        ),
      ),
    );
  }
}

class _ModeCard extends StatelessWidget {
  const _ModeCard({
    required this.icon,
    required this.title,
    required this.body,
    required this.price,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String body;
  final String price;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return _Selectable(
      selected: selected,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: selected ? IdrColors.blue100 : IdrColors.zinc100,
                    borderRadius: BorderRadius.circular(IdrRadius.lg),
                  ),
                  child: Icon(
                    icon,
                    size: 18,
                    color: selected ? IdrColors.accent : IdrColors.zinc600,
                  ),
                ),
                const Spacer(),
                _RadioDot(selected: selected),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              title,
              style: IdrText.body(
                size: 14,
                weight: FontWeight.w600,
                color: IdrColors.zinc900,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              body,
              style: IdrText.body(
                size: 12,
                color: IdrColors.zinc500,
                height: 1.4,
              ),
            ),
            const Spacer(),
            const SizedBox(height: 16),
            const Divider(height: 1, color: IdrColors.zinc200),
            const SizedBox(height: 12),
            Text(
              price,
              style: IdrText.body(
                size: 13,
                weight: FontWeight.w600,
                color: IdrColors.zinc900,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Step 2 for Enterprise / Service Provider: create a new entity or join an
/// existing one by its slug. Joining keeps every existing rule (owner or
/// admin to register, first owner machine becomes the admin).
class _EntitySetup extends StatefulWidget {
  const _EntitySetup({
    required this.controller,
    required this.plan,
    required this.onBack,
  });

  final TargetController controller;
  final IdrBusinessPlan plan;
  final VoidCallback onBack;

  @override
  State<_EntitySetup> createState() => _EntitySetupState();
}

class _EntitySetupState extends State<_EntitySetup> {
  final _name = TextEditingController();
  final _slug = TextEditingController();
  bool _create = true;

  /// The slug follows the name until the user edits it.
  bool _slugEdited = false;

  TargetController get c => widget.controller;

  @override
  void dispose() {
    _name.dispose();
    _slug.dispose();
    super.dispose();
  }

  bool get _valid =>
      TargetController.orgSlugProblem(_slug.text) == null &&
      (!_create || _name.text.trim().isNotEmpty);

  Future<void> _submit() async {
    final provider = widget.plan == IdrBusinessPlan.serviceProvider;
    if (_create) {
      await c.createEntity(widget.plan, name: _name.text, slug: _slug.text);
    } else if (provider) {
      await c.setupProvider(_slug.text);
    } else {
      await c.setupEnterprise(slug: _slug.text);
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = widget.plan == IdrBusinessPlan.serviceProvider;
    final slug = _slug.text.trim().toLowerCase();
    final slugProblem = slug.isEmpty
        ? null
        : TargetController.orgSlugProblem(_slug.text);
    return FlowScaffold(
      controller: c,
      title: provider ? 'Set up your service provider' : 'Set up your organization',
      subtitle: 'Create a new entity or connect to an existing one.',
      steps: _steps,
      step: 1,
      maxWidth: 520,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _OptionRow(
            icon: Icons.add_circle_outline,
            title: provider ? 'Create a provider' : 'Create an organization',
            body: 'Set up a new entity.',
            selected: _create,
            onTap: c.busy ? null : () => setState(() => _create = true),
          ),
          const SizedBox(height: 8),
          _OptionRow(
            icon: Icons.group_outlined,
            title: provider ? 'Join a provider' : 'Join an organization',
            body: 'Connect this device to an existing entity.',
            selected: !_create,
            onTap: c.busy ? null : () => setState(() => _create = false),
          ),
          const SizedBox(height: 16),
          const Divider(height: 1, color: IdrColors.zinc200),
          const SizedBox(height: 16),
          if (_create) ...[
            IdrField(
              label: provider ? 'Provider name' : 'Organization name',
              child: IdrTextField(
                controller: _name,
                hint: 'e.g. Acme Technologies',
                onChanged: (v) => setState(() {
                  if (!_slugEdited) {
                    _slug.text = TargetController.slugFromName(v);
                  }
                }),
              ),
            ),
            const SizedBox(height: 12),
          ],
          IdrField(
            label: 'Entity slug',
            hint: _create
                ? 'This unique identifier will be used in your IDR addresses. It cannot be changed later.'
                : 'Ask the owner for it, or copy it from the billing portal.',
            child: IdrTextField(
              controller: _slug,
              hint: 'acme-technologies',
              mono: true,
              onChanged: (_) => setState(() => _slugEdited = true),
            ),
          ),
          if (slugProblem != null) ...[
            const SizedBox(height: 6),
            Text(
              slugProblem,
              style: IdrText.body(size: 12, color: IdrColors.red700),
            ),
          ],
          if (slug.isNotEmpty && slugProblem == null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: IdrColors.zinc50,
                border: Border.all(color: IdrColors.zinc200),
                borderRadius: BorderRadius.circular(IdrRadius.lg),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Example device address',
                    style: IdrText.body(size: 12, color: IdrColors.zinc500),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    dnsFqhn('laptop--$slug.idr.to'),
                    overflow: TextOverflow.ellipsis,
                    style: IdrText.mono(size: 12, color: IdrColors.accent),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 20),
          IdrButton(
            label: 'Continue',
            variant: IdrButtonVariant.primary,
            size: IdrButtonSize.lg,
            expand: true,
            loading: c.busy,
            onPressed: c.busy || !_valid ? null : _submit,
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              IdrButton(
                label: 'Change mode',
                icon: Icons.arrow_back,
                variant: IdrButtonVariant.ghost,
                size: IdrButtonSize.sm,
                onPressed: c.busy ? null : widget.onBack,
              ),
              const Spacer(),
              IdrButton(
                label: 'Sign out',
                variant: IdrButtonVariant.ghost,
                size: IdrButtonSize.sm,
                onPressed: c.busy ? null : c.signOut,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// One create/join choice: icon, title, one line, radio on the right.
class _OptionRow extends StatelessWidget {
  const _OptionRow({
    required this.icon,
    required this.title,
    required this.body,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String body;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return _Selectable(
      selected: selected,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Icon(
              icon,
              size: 20,
              color: selected ? IdrColors.accent : IdrColors.zinc500,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    overflow: TextOverflow.ellipsis,
                    style: IdrText.body(
                      size: 14,
                      weight: FontWeight.w600,
                      color: IdrColors.zinc900,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    body,
                    overflow: TextOverflow.ellipsis,
                    style: IdrText.body(size: 12, color: IdrColors.zinc500),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            _RadioDot(selected: selected),
          ],
        ),
      ),
    );
  }
}

/// Activation: a free trial (when Billing offers one) or the paid plan.
/// One primary action; checkout in the browser is checked again when the
/// app comes back to the front (and on "Check again").
class BillingScreen extends StatefulWidget {
  const BillingScreen({super.key, required this.controller});

  final TargetController controller;

  @override
  State<BillingScreen> createState() => _BillingScreenState();
}

/// Three short points per plan (the full list lives on the portal).
List<String> _planHighlights(IdrBusinessPlan plan) => switch (plan) {
  IdrBusinessPlan.personal => const [
    'Up to 5 machines',
    'Secure *.idr.to addresses',
    'Private access to your devices',
  ],
  IdrBusinessPlan.enterprise => const [
    'Your company name as the org id',
    'Admins approve every machine',
    'Access stays inside your org',
  ],
  IdrBusinessPlan.serviceProvider => const [
    'One seat per machine you operate',
    'Optional customer domain',
    'Guest access when your package allows it',
  ],
};

class _BillingScreenState extends State<BillingScreen> {
  String? _fallbackUrl;
  TrialOffer? _trial;
  bool _waitingForCheckout = false;
  late final AppLifecycleListener _lifecycle;

  TargetController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        if (_waitingForCheckout && !c.busy) c.refreshSubscription();
      },
    );
    _loadTrial();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _loadTrial() async {
    final plan = c.plan ?? IdrBusinessPlan.personal;
    final offer = await c.target.trialOffer(plan.planCode);
    if (mounted) setState(() => _trial = offer);
  }

  Future<void> _buy() async {
    final url = await c.run(
      'Opening checkout',
      () => c.openPortal(c.portalPaths.subscribe),
    );
    if (mounted) {
      setState(() {
        _fallbackUrl = url;
        _waitingForCheckout = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final plan = c.plan ?? IdrBusinessPlan.personal;
    final org = c.org;
    final managedByOthers = org != null && !canBill(org.role);
    final trial = managedByOthers ? null : _trial;
    return FlowScaffold(
      controller: c,
      title: 'Get started with ${plan.title}',
      maxWidth: 520,
      subtitle: org == null
          ? 'Connect your devices securely with IDR.'
          : 'Billed to ${org.name} (${org.slug}), you are ${org.role}.',
      steps: _steps,
      step: 2,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (managedByOthers) ...[
            IdrAlert(
              tone: IdrTone.warning,
              title: 'Billing is managed by owners and admins',
              message:
                  'Ask an owner of ${org.name} to subscribe, then check again.',
            ),
            const SizedBox(height: 12),
          ],
          if (trial != null) ...[
            _OfferCard(
              title: 'Free trial',
              price: '${trial.days} days',
              points: [
                'Up to ${trial.machines} machines',
                'Secure device connectivity',
                'No credit card required',
              ],
              action: IdrButton(
                label: 'Start free trial',
                variant: IdrButtonVariant.primary,
                size: IdrButtonSize.lg,
                expand: true,
                loading: c.busy,
                onPressed: c.busy ? null : c.startTrial,
              ),
            ),
            const SizedBox(height: 12),
          ],
          _OfferCard(
            title: '${plan.title} plan',
            price: plan.checkoutPrice.replaceFirst('US', ''),
            cadence: '/ ${plan.checkoutCadence.replaceFirst('per ', '')}',
            points: _planHighlights(plan),
            action: managedByOthers
                ? IdrButton(
                    label: 'Check again',
                    expand: true,
                    loading: c.busy,
                    onPressed: c.busy ? null : c.refreshSubscription,
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      IdrButton(
                        label: 'Buy ${plan.title} plan',
                        icon: Icons.open_in_new,
                        // Primary only when there is no trial to start.
                        variant: trial == null
                            ? IdrButtonVariant.primary
                            : IdrButtonVariant.secondary,
                        size: IdrButtonSize.lg,
                        expand: true,
                        onPressed: c.busy ? null : _buy,
                      ),
                      if (_waitingForCheckout) ...[
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Flexible(
                              child: Text(
                                'Finished checkout in the browser?',
                                style: IdrText.body(
                                  size: 12,
                                  color: IdrColors.zinc500,
                                ),
                              ),
                            ),
                            IdrButton(
                              label: 'Check again',
                              variant: IdrButtonVariant.ghost,
                              size: IdrButtonSize.sm,
                              loading: c.busy,
                              onPressed: c.busy ? null : c.refreshSubscription,
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
          ),
          if (_fallbackUrl != null) ...[
            const SizedBox(height: 12),
            IdrAlert(
              tone: IdrTone.info,
              title: 'Could not open a browser',
              message: 'Visit this address to continue:\n$_fallbackUrl',
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              if (c.registration == null)
                IdrButton(
                  label: 'Change mode',
                  icon: Icons.arrow_back,
                  variant: IdrButtonVariant.ghost,
                  size: IdrButtonSize.sm,
                  onPressed: c.busy ? null : c.changeMode,
                ),
              const Spacer(),
              IdrButton(
                label: 'Sign out',
                variant: IdrButtonVariant.ghost,
                size: IdrButtonSize.sm,
                onPressed: c.busy ? null : c.signOut,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// One offer: title and price on top, three points, one action.
class _OfferCard extends StatelessWidget {
  const _OfferCard({
    required this.title,
    required this.price,
    required this.points,
    required this.action,
    this.cadence,
  });

  final String title;
  final String price;
  final String? cadence;
  final List<String> points;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    return IdrCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(child: Text(title, style: IdrText.display(size: 17))),
              Text(price, style: IdrText.display(size: 17)),
              if (cadence != null)
                Text(
                  ' $cadence',
                  style: IdrText.body(size: 12, color: IdrColors.zinc500),
                ),
            ],
          ),
          const SizedBox(height: 12),
          for (final p in points)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  const Icon(Icons.check, size: 14, color: IdrColors.green600),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      p,
                      style: IdrText.body(size: 13, color: IdrColors.zinc700),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 8),
          action,
        ],
      ),
    );
  }
}

/// Runs finish-setup (admin CA) when billing is already paid.
class FinishSetupScreen extends StatefulWidget {
  const FinishSetupScreen({super.key, required this.controller});

  final TargetController controller;

  @override
  State<FinishSetupScreen> createState() => _FinishSetupScreenState();
}

class _FinishSetupScreenState extends State<FinishSetupScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!widget.controller.busy) widget.controller.resumeSetup();
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    if (c.isAdminMachine && (!c.adminCaReady || c.showBackupStep)) {
      return FlowScaffold(
        controller: c,
        title: 'Root admin device',
        subtitle: 'Set up the key that approves your devices.',
        steps: _steps,
        step: 2,
        child: CaSetupPage(controller: c),
      );
    }
    return FlowScaffold(
      controller: c,
      title: 'Setting up this machine',
      subtitle: 'Creating the admin certificate authority on this machine.',
      steps: _steps,
      step: 2,
      child: c.error == null
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : IdrButton(
              label: 'Try again',
              variant: IdrButtonVariant.primary,
              onPressed: c.busy ? null : c.resumeSetup,
            ),
    );
  }
}

class RegisterScreen extends StatelessWidget {
  const RegisterScreen({super.key, required this.controller});

  final TargetController controller;

  @override
  Widget build(BuildContext context) {
    return FlowScaffold(
      controller: controller,
      title: 'Register this machine',
      subtitle:
          'Give it a short name. Others reach it at name--account.idr.to.',
      steps: _steps,
      step: 3,
      child: RegisterForm(controller: controller),
    );
  }
}

/// Enterprise "Register device": [RegisterForm] in a dialog.
Future<void> showRegisterDeviceDialog(BuildContext context, TargetController c) =>
    showDialog<void>(
      context: context,
      builder: (_) => ListenableBuilder(
        listenable: c,
        builder: (_, _) => RegisterForm(controller: c, dialog: true),
      ),
    );

/// Host registration form (`idr <mode> register <host>`), for every mode.
class RegisterForm extends StatefulWidget {
  const RegisterForm({super.key, required this.controller, this.dialog = false});

  final TargetController controller;

  /// Laid out as the Register device dialog (closes once registered).
  final bool dialog;

  @override
  State<RegisterForm> createState() => _RegisterFormState();
}

class _RegisterFormState extends State<RegisterForm> {
  final _host = TextEditingController();
  final _zone = TextEditingController();
  final _tenantId = TextEditingController();
  final _tenantName = TextEditingController();
  final _tenantOrg = TextEditingController();
  String? _tenant;
  String? _hostHint;
  bool _checking = false;

  /// Register was pressed in the dialog: its error shows there, not behind it.
  bool _tried = false;

  /// Enterprise: where the user's role lets this machine register (org root
  /// and/or zones); null while loading. Personal/SP don't use it.
  RegisterScope? _scope;

  TargetController get c => widget.controller;
  IdrBusinessPlan get plan => c.plan ?? IdrBusinessPlan.personal;
  bool get _enterprise => plan == IdrBusinessPlan.enterprise;

  /// '' = organization root, else a zone path.
  List<String> get _places => [
    if (_scope?.root ?? false) '',
    for (final z in _scope?.zones ?? const <ZoneChoice>[]) z.zone,
  ];

  @override
  void initState() {
    super.initState();
    if (_enterprise) {
      c.registrationScope().then((s) {
        if (!mounted) return;
        setState(() {
          _scope = s;
          // Root first; a zone-only user starts in their first zone.
          final places = _places;
          _zone.text = places.isEmpty ? '' : places.first;
        });
      });
    }
  }

  @override
  void dispose() {
    for (final t in [
      _host,
      _zone,
      _tenantId,
      _tenantName,
      _tenantOrg,
    ]) {
      t.dispose();
    }
    super.dispose();
  }

  String? get _zoneValue =>
      _zone.text.trim().isEmpty ? null : _zone.text.trim().toLowerCase();

  /// Zone choice for Enterprise: nothing when there is one place (it is
  /// used automatically), a selector limited to the user's places otherwise.
  List<Widget> _zonePicker() {
    final scope = _scope;
    if (!_enterprise) return const [];
    if (scope == null) {
      return [
        const SizedBox(height: 12),
        Text('Checking your zones…', style: IdrText.body(size: 12, color: IdrColors.zinc500)),
      ];
    }
    final places = _places;
    if (places.isEmpty) {
      return const [
        SizedBox(height: 14),
        IdrAlert(
          tone: IdrTone.warning,
          title: 'No zone yet',
          message: 'Ask the organization owner or a zone admin to add you to a zone.',
        ),
      ];
    }
    if (places.length == 1) return const [];
    String role(String z) => scope.zones.firstWhere((x) => x.zone == z).role;
    return [
      const SizedBox(height: 14),
      IdrField(
        label: 'Zone',
        hint: 'Only zones you belong to are listed.',
        child: IdrSelect<String>(
          value: _zone.text,
          options: [
            for (final p in places)
              IdrOption(value: p, label: p.isEmpty ? 'Organization root' : '$p (${role(p)})'),
          ],
          onChanged: (v) => setState(() {
            _zone.text = v;
            _hostHint = null;
          }),
        ),
      ),
    ];
  }

  Future<void> _check() async {
    final problem = TargetController.hostProblem(_host.text);
    if (problem != null) {
      setState(() => _hostHint = problem);
      return;
    }
    setState(() => _checking = true);
    final r = await c.checkHost(
      _host.text,
      zone: _zoneValue,
      entityId: _scope?.entityId,
    );
    if (!mounted) return;
    setState(() {
      _checking = false;
      _hostHint = r == null
          ? 'Could not check availability.'
          : r.available
          ? '${dnsFqhn(r.fqhn)} is available.'
          : '${dnsFqhn(r.fqhn)} is taken. Pick another name.';
    });
  }

  Future<void> _register() async {
    setState(() => _tried = true);
    await c.registerMachine(
      _host.text,
      zone: _zoneValue,
      tenantId: _tenant,
    );
    if (widget.dialog && mounted && c.registration != null) {
      Navigator.pop(context);
    }
  }

  /// The dialog: host, zone (only when there's a choice), address preview.
  Widget _dialog(bool ready) {
    final host = _host.text.trim().toLowerCase();
    final entity = _scope?.entityId ?? c.target.entityId ?? 'company';
    final address = dnsFqhn(
      '${EnterpriseFqhn.leftHand(hostLabel: host.isEmpty ? 'workstation' : host, zonePath: EnterpriseFqhn.parseZonePath(_zone.text))}'
      '--$entity.idr.to',
    );
    return IdrFormDialog(
      icon: Icons.desktop_windows_outlined,
      title: 'Register this device',
      subtitle: 'Enable this device as an IDR Target.',
      body: [
        if (_tried && !c.busy && c.error != null) ...[
          IdrAlert(tone: IdrTone.error, title: 'Could not register', message: c.error),
          const SizedBox(height: 14),
        ],
        IdrField(
          label: 'Host name',
          required: true,
          hint: _hostHint ?? 'Lowercase letters, numbers and hyphens.',
          child: IdrTextField(
            controller: _host,
            hint: 'e.g. workstation',
            onChanged: (_) => setState(() => _hostHint = null),
          ),
        ),
        ..._zonePicker(),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
          decoration: BoxDecoration(color: IdrColors.zinc50, borderRadius: BorderRadius.circular(IdrRadius.lg)),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Device address', style: IdrText.body(size: 12, color: IdrColors.zinc500)),
                    const SizedBox(height: 4),
                    Text(address, style: IdrText.body(weight: FontWeight.w600, color: IdrColors.accent)),
                  ],
                ),
              ),
              IdrButton(
                label: 'Check',
                variant: IdrButtonVariant.ghost,
                size: IdrButtonSize.sm,
                loading: _checking,
                onPressed: c.busy || _checking || host.isEmpty ? null : _check,
              ),
            ],
          ),
        ),
      ],
      actions: [
        IdrButton(label: 'Cancel', onPressed: () => Navigator.pop(context)),
        IdrButton(
          label: 'Register device',
          variant: IdrButtonVariant.primary,
          loading: c.busy,
          onPressed: c.busy || !ready ? null : _register,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final isProvider = plan == IdrBusinessPlan.serviceProvider;
    final ready =
        TargetController.hostProblem(_host.text) == null &&
        (!isProvider || _tenant != null) &&
        (!_enterprise || _places.isNotEmpty);
    if (widget.dialog) return _dialog(ready);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isProvider) ..._tenantPicker(),
        IdrField(
          label: 'Host name',
          required: true,
          hint:
              _hostHint ??
              'Lowercase letters, digits and -. For example: laptop',
          child: IdrTextField(
            controller: _host,
            hint: 'laptop',
            onChanged: (_) => setState(() => _hostHint = null),
          ),
        ),
        ..._zonePicker(),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: IdrButton(
                label: 'Check name',
                loading: _checking,
                onPressed: c.busy || _checking || _host.text.trim().isEmpty
                    ? null
                    : _check,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 2,
              child: IdrButton(
                label: 'Register',
                variant: IdrButtonVariant.primary,
                loading: c.busy,
                onPressed: c.busy || !ready ? null : _register,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (c.registration == null && !c.isAdminMachine)
          Text(
            'Unless this machine is the admin, an admin approves it before it can serve.',
            style: IdrText.body(
              size: 12,
              color: IdrColors.zinc400,
              height: 1.4,
            ),
          ),
      ],
    );
  }

  List<Widget> _tenantPicker() {
    return [
      if (c.tenants.isNotEmpty) ...[
        IdrField(
          label: 'Customer tenant',
          required: true,
          hint: 'One machine serves one tenant.',
          child: IdrSelect<String?>(
            value: _tenant,
            options: [
              const IdrOption(value: null, label: 'Choose a tenant'),
              for (final t in c.tenants)
                IdrOption(value: t.id, label: '${t.id} (${t.name})'),
            ],
            onChanged: (v) => setState(() => _tenant = v),
          ),
        ),
        const SizedBox(height: 12),
      ],
      IdrAccordion(
        label: c.tenants.isEmpty ? 'Add your first tenant' : 'Add a tenant',
        initiallyOpen: c.tenants.isEmpty,
        child: Column(
          children: [
            IdrField(
              label: 'Tenant id',
              child: IdrTextField(
                controller: _tenantId,
                hint: 'acme',
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(height: 8),
            IdrField(
              label: 'Display name',
              child: IdrTextField(controller: _tenantName, hint: 'Acme Corp'),
            ),
            const SizedBox(height: 8),
            IdrField(
              label: 'Customer billing org',
              hint: 'Optional. The customer\'s org pays for its seats (you must be owner or admin there). Default: your provider org.',
              child: IdrTextField(controller: _tenantOrg, hint: 'acme'),
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: IdrButton(
                label: 'Add tenant',
                size: IdrButtonSize.sm,
                onPressed: c.busy || _tenantId.text.trim().isEmpty
                    ? null
                    : () async {
                        await c.addTenant(
                          _tenantId.text,
                          name: _tenantName.text,
                          billingOrg: _tenantOrg.text,
                        );
                        if (c.error == null) {
                          setState(() {
                            _tenant = _tenantId.text.trim().toLowerCase();
                            _tenantId.clear();
                            _tenantName.clear();
                            _tenantOrg.clear();
                          });
                        }
                      },
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 12),
    ];
  }
}
