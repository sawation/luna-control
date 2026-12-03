class ProviderError implements Exception {
  const ProviderError(this.message);
  final String message;
  @override
  String toString() => message;
}

class AccountChoice {
  const AccountChoice(this.id, this.label, this.connected);
  final String id, label;
  final bool connected;
}

class ModelChoice {
  const ModelChoice(this.id, this.label, this.efforts);
  final String id, label;
  final List<String> efforts;
}

abstract interface class Subscription {
  bool get supported;
  bool get confirmed;
  Future<List<AccountChoice>> accounts();
  Future<String?> activeId();
  Future<void> signIn({String? clientId});
  Future<void> select(String id);
  Future<bool> signOut();
  Future<List<ModelChoice>> models();
  Future<void> selectModel(String id, String? effort);
  Future<(String?, String?)> selection();
  Future<void> confirmPlanOnly(bool value);
  Stream<String> send(
    List<Map<String, String>> messages,
    Map<String, dynamic> context,
  );
}
