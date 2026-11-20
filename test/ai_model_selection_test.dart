import 'package:flutter_test/flutter_test.dart';
import 'package:studyflow_pdf/providers/app_state.dart';

/// Keeps a retired model id from outliving the model.
///
/// The settings dropdown is the only writer of the saved model, so a value
/// persisted before a provider retires that model is never revalidated. The
/// chat and the translation service then send it on every request and the user
/// sees `model_decommissioned` — which is exactly what happened with
/// `gemini-2.5-flash`, `llama-3.3-70b-versatile` and `mixtral-8x7b-32768`.
/// The tests hold the sanitising rule that map any such id onto the first
/// model the app can still call.
void main() {
  const gemini = ['gemini-3.8-flash', 'gemini-3.5-flash'];
  const groq = [
    'openai/gpt-oss-120b',
    'openai/gpt-oss-20b',
    'qwen/qwen3.8-27b',
  ];

  group('AppProvider.resolveModel', () {
    test('a retired Gemini model falls back to the first live model', () {
      expect(
        AppProvider.resolveModel('gemini-2.5-flash', gemini),
        'gemini-3.8-flash',
      );
    });

    test('a retired Groq model falls back to the first live model', () {
      expect(
        AppProvider.resolveModel('mixtral-8x7b-32768', groq),
        'openai/gpt-oss-120b',
      );
      expect(
        AppProvider.resolveModel('llama-3.3-70b-versatile', groq),
        'openai/gpt-oss-120b',
      );
    });

    test('a live saved model is kept as it was chosen', () {
      expect(
        AppProvider.resolveModel('gemini-3.5-flash', gemini),
        'gemini-3.5-flash',
      );
      expect(
        AppProvider.resolveModel('qwen/qwen3.8-27b', groq),
        'qwen/qwen3.8-27b',
      );
    });

    test('no saved value means the first model, not the old default', () {
      expect(AppProvider.resolveModel(null, gemini), 'gemini-3.8-flash');
      expect(AppProvider.resolveModel(null, groq), 'openai/gpt-oss-120b');
    });

    test('an empty list cannot invent a model', () {
      expect(
        AppProvider.resolveModel('gemini-2.5-flash', const []),
        'gemini-2.5-flash',
      );
      expect(AppProvider.resolveModel(null, const []), '');
    });

    test('the shipped lists no longer name a retired model', () {
      expect(AppProvider.geminiModelsList, isNot(contains('gemini-2.5-flash')));
      expect(AppProvider.geminiModelsList, isNot(contains('gemini-2.0-flash')));
      expect(
        AppProvider.groqModelsList,
        isNot(contains('llama-3.3-70b-versatile')),
      );
      expect(
        AppProvider.groqModelsList,
        isNot(contains('llama-3.1-8b-instant')),
      );
      expect(AppProvider.groqModelsList, isNot(contains('mixtral-8x7b-32768')));
    });
  });
}
