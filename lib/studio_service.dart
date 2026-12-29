import 'studio_service_api.dart';
import 'studio_service_web.dart'
    if (dart.library.io) 'studio_service_native.dart';

export 'studio_service_api.dart';

StudioService createStudioService() => StudioServiceImpl();
