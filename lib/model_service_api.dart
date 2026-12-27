abstract class ModelService {
  Future<void> prepare();
  Future<String> ask(String prompt);
  String get status;
}
