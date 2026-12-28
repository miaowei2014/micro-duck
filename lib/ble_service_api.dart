abstract class BleSpeakerService {
  Future<void> connect();
  Future<bool> sendText(String text);
  String get status;
  bool get isConnected;
  bool get hasError;
}
