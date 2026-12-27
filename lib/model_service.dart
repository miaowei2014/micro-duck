import 'model_service_api.dart';
import 'model_service_web.dart' if (dart.library.io) 'model_service_native.dart';

ModelService createModelService() => ModelServiceImpl();
