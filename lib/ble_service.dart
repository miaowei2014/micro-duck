import 'ble_service_api.dart';
import 'ble_service_web.dart' if (dart.library.io) 'ble_service_native.dart';

BleSpeakerService createBleSpeakerService() => BleSpeakerServiceImpl();
