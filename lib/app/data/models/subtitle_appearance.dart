class SubtitleAppearance {
  const SubtitleAppearance({
    this.fontSize = 32,
    this.background = defaultBackground,
    this.color = white,
    this.outline = false,
    this.bold = false,
    this.lift = 0,
  });

  static const minFontSize = 20.0;
  static const maxFontSize = 64.0;
  static const maxLift = 300.0;
  static const defaultBackground = 170 / 255;
  static const white = 0xffffffff;

  final double fontSize;
  /// Opacity of the black box behind the text.
  final double background;
  final int color;
  final bool outline;
  final bool bold;
  /// Extra distance from the bottom in logical pixels.
  final double lift;

  /// Older versions stored `background` as an on/off switch.
  factory SubtitleAppearance.fromJson(Map? data) {
    const defaults = SubtitleAppearance();
    if (data == null) return defaults;
    final fontSize = data['fontSize'], background = data['background'], color = data['color'];
    final outline = data['outline'], bold = data['bold'], lift = data['lift'];
    return SubtitleAppearance(
      fontSize: fontSize is num && fontSize.isFinite ? fontSize.toDouble().clamp(minFontSize, maxFontSize) : defaults.fontSize,
      background: background == false ? 0
          : background is num && background.isFinite ? background.toDouble().clamp(0, 1) : defaults.background,
      color: color is int ? color : defaults.color,
      outline: outline is bool && outline,
      bold: bold is bool && bold,
      lift: lift is num && lift.isFinite ? lift.toDouble().clamp(0, maxLift) : 0,
    );
  }

  static bool isValid(Object? data) {
    if (data is! Map || data.keys.any((key) => !const ['fontSize', 'background', 'color', 'outline', 'bold', 'lift'].contains(key))) {
      return false;
    }
    bool inRange(Object? value, num min, num max) => value is num && value >= min && value <= max;
    final background = data['background'];
    return inRange(data['fontSize'], minFontSize, maxFontSize)
        && (background is bool || inRange(background, 0, 1))
        && (!data.containsKey('color') || data['color'] is int)
        && (!data.containsKey('outline') || data['outline'] is bool)
        && (!data.containsKey('bold') || data['bold'] is bool)
        && (!data.containsKey('lift') || inRange(data['lift'], 0, maxLift));
  }

  Map<String, dynamic> toJson() => {
    'fontSize': fontSize, 'background': background, 'color': color, 'outline': outline, 'bold': bold, 'lift': lift,
  };

  SubtitleAppearance copyWith({double? fontSize, double? background, int? color, bool? outline, bool? bold, double? lift}) =>
      SubtitleAppearance(
        fontSize: fontSize ?? this.fontSize,
        background: background ?? this.background,
        color: color ?? this.color,
        outline: outline ?? this.outline,
        bold: bold ?? this.bold,
        lift: lift ?? this.lift,
      );

  @override
  bool operator ==(Object other) => other is SubtitleAppearance && other.fontSize == fontSize && other.background == background
      && other.color == color && other.outline == outline && other.bold == bold && other.lift == lift;

  @override
  int get hashCode => Object.hash(fontSize, background, color, outline, bold, lift);
}
