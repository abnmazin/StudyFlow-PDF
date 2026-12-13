import 'package:flutter_test/flutter_test.dart';
import 'package:studyflow_pdf/services/translation_service.dart';

/// Keeps the shared provider refactor honest: the translation wording must
/// stay byte-for-byte the same, while the new explain prompt asks for plain
/// Arabic because the result is saved into DraggableTextWidget.
void main() {
  const passage = 'The channel gain follows a Rayleigh distribution.';

  group('buildArabicExplanationPrompt', () {
    test('asks for a concise Arabic explanation in plain text', () {
      final prompt = buildArabicExplanationPrompt(passage);

      expect(prompt, contains('العربية'));
      expect(prompt, contains('مختصر'));
      expect(prompt, contains('بدون Markdown'));
      expect(prompt, contains('بدون LaTeX'));
      expect(prompt, isNot(contains('Translate the following text')));
    });

    test('keeps the selected passage verbatim', () {
      expect(buildArabicExplanationPrompt(passage), contains(passage));
    });
  });

  group('buildTranslationPrompt', () {
    test('keeps the original translation wording after the refactor', () {
      expect(
        buildTranslationPrompt(passage),
        'Translate the following text to Arabic (or English if it is already Arabic). Only return the translated text without any conversational filler:\n\n$passage',
      );
    });
  });
}
