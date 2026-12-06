import 'package:idr_target/idr_target.dart';
import 'package:test/test.dart';

void main() {
  TargetUserState state(IdrBusinessPlan plan, String? slug) =>
      TargetUserState(planCode: plan.planCode, orgSlug: slug);

  test('Enterprise machines live under the org slug', () {
    expect(state(IdrBusinessPlan.enterprise, ' Acme ').enterpriseEntity, 'acme');
  });

  test('Personal and Service Provider keep the email entity', () {
    expect(state(IdrBusinessPlan.personal, 'acme').enterpriseEntity, isNull);
    expect(
      state(IdrBusinessPlan.serviceProvider, 'acme').enterpriseEntity,
      isNull,
    );
  });

  test('Enterprise before an org is bound falls back to the email', () {
    expect(state(IdrBusinessPlan.enterprise, null).enterpriseEntity, isNull);
  });

  test('the bound org survives a restart', () {
    final restored = TargetUserState.fromJson(
      state(IdrBusinessPlan.enterprise, 'acme').toJson(),
    );
    expect(restored.enterpriseEntity, 'acme');
    expect(restored.copyWith(clearOrgSlug: true).enterpriseEntity, isNull);
  });
}
