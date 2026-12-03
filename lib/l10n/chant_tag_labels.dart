import '../core/constants/chant_songs.dart';
import 'generated/app_localizations.dart';

/// 佛曲分類標籤的顯示文字
String chantTagLabel(AppLocalizations l10n, ChantTag tag) {
  switch (tag) {
    case ChantTag.fourCharAmitabha:
      return l10n.chantTagFourCharAmitabha;
    case ChantTag.sixCharAmitabha:
      return l10n.chantTagSixCharAmitabha;
    case ChantTag.brisk:
      return l10n.chantTagBrisk;
    case ChantTag.briskMedium:
      return l10n.chantTagBriskMedium;
    case ChantTag.slowSolemn:
      return l10n.chantTagSlowSolemn;
    case ChantTag.earthBell:
      return l10n.chantTagEarthBell;
    case ChantTag.lingyan:
      return l10n.chantTagLingyan;
    case ChantTag.chenYouHong:
      return l10n.chantTagChenYouHong;
    case ChantTag.ai:
      return l10n.chantTagAI;
  }
}
