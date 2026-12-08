import 'package:supabase_flutter/supabase_flutter.dart';

class BackendService {
  BackendService._();

  static const projectUrl = 'https://lzmqebehfihmnurvilty.supabase.co';

  static const publishableKey =
      'sb_publishable_g0p8AHe5rrBwK5DuZdFx8g_mtaUJPzz';

  static Future<void> initialize() async {
    await Supabase.initialize(url: projectUrl, publishableKey: publishableKey);
  }

  static SupabaseClient get client => Supabase.instance.client;
}
