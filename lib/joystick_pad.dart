import 'package:material_ui/material_ui.dart';

/// 游戏手柄摇杆（视频模式方向控制，替代原 4 个方向按键）。
///
/// 使用 `assets/joystick/` 里的手柄左摇杆图片：圆环内拖动，
/// 输出归一化方向 (nx, ny) ∈ [-1,1]²（右为 +x，下为 +y），
/// 松手回中并回调 [onEnd]。
class JoystickPad extends StatefulWidget {
  const JoystickPad({
    super.key,
    required this.onChange,
    required this.onEnd,
    this.size = 136,
  });

  /// 拖动中回调：nx/ny 为摇杆头相对圆心的归一化偏移（含死区，0 表示该轴无输入）。
  final void Function(double nx, double ny) onChange;

  /// 松手 / 手势取消：停止运动。
  final VoidCallback onEnd;

  /// 控件边长（逻辑像素），正方形。
  final double size;

  @override
  State<JoystickPad> createState() => _JoystickPadState();
}

class _JoystickPadState extends State<JoystickPad> {
  /// 图片原始几何（base.png 为 152×152）：圆心居中，外圈 r=68，摇杆头 r=43。
  static const double _imgSize = 152;
  static const double _bezelR = 68;
  static const double _knobR = 43;

  /// 摇杆头中心最大行程（图片像素）= 外圈半径 - 摇杆头半径。
  static const double _maxTravelImg = _bezelR - _knobR; // 25

  /// 归一化死区（低于该比例视为回到中位，避免抖动误触发）。
  static const double _deadZone = 0.15;

  Offset _knob = Offset.zero; // 摇杆头相对圆心的偏移（逻辑像素）
  bool _dragging = false;

  double get _scale => widget.size / _imgSize;
  double get _maxTravel => _maxTravelImg * _scale;
  double get _knobSize => _knobR * 2 * _scale;

  void _updateFrom(Offset localPos) {
    final center = Offset(widget.size / 2, widget.size / 2);
    var delta = localPos - center;
    if (delta.distance > _maxTravel) {
      delta = Offset.fromDirection(delta.direction, _maxTravel);
    }
    var nx = delta.dx / _maxTravel;
    var ny = delta.dy / _maxTravel;
    nx = nx.abs() < _deadZone ? 0 : nx;
    ny = ny.abs() < _deadZone ? 0 : ny;
    if (mounted) setState(() => _knob = delta);
    widget.onChange(nx, ny);
  }

  void _release() {
    if (mounted) {
      setState(() {
        _dragging = false;
        _knob = Offset.zero;
      });
    }
    widget.onEnd();
  }

  @override
  Widget build(BuildContext context) {
    final half = widget.size / 2;
    return Semantics(
      button: true,
      label: '方向摇杆',
      child: GestureDetector(
        key: const Key('joystick_pad'),
        behavior: HitTestBehavior.opaque,
        onPanStart: (d) {
          _dragging = true;
          _updateFrom(d.localPosition);
        },
        onPanUpdate: (d) => _updateFrom(d.localPosition),
        onPanEnd: (_) => _release(),
        onPanCancel: _release,
        child: SizedBox(
          width: widget.size,
          height: widget.size,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Image.asset(
                'assets/joystick/base.png',
                width: widget.size,
                height: widget.size,
                fit: BoxFit.fill,
                filterQuality: FilterQuality.medium,
              ),
              AnimatedPositioned(
                // 拖动中跟手（零时长），松手后弹回中位。
                duration: _dragging ? Duration.zero : const Duration(milliseconds: 160),
                curve: Curves.easeOut,
                left: half + _knob.dx - _knobSize / 2,
                top: half + _knob.dy - _knobSize / 2,
                child: Container(
                  width: _knobSize,
                  height: _knobSize,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.28),
                        blurRadius: 3,
                        offset: const Offset(0, 1.5),
                      ),
                    ],
                  ),
                  child: ClipOval(
                    child: Image.asset(
                      'assets/joystick/knob.png',
                      fit: BoxFit.fill,
                      filterQuality: FilterQuality.medium,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
