import 'ble_service_api.dart';

/// Web 端不支持 BLE GATT 连接，仅保留占位。
class BleSpeakerServiceImpl implements BleSpeakerService {
  String _status = 'Web 模式不支持 BLE（请在 iOS App 中连接 duck）';

  @override
  String get status => _status;

  @override
  bool get isConnected => false;

  @override
  Future<void> connect() async {
    _status = 'Web 模式不支持 BLE（请在 iOS App 中连接 duck）';
  }

  @override
  Future<bool> sendText(String text) async {
    _status = 'Web 模式不支持 BLE（请在 iOS App 中连接 duck）';
    return false;
  }
}
