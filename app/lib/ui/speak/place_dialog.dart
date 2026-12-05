import 'package:material_ui/material_ui.dart';

import '../../core/places.dart';
import '../common.dart';

/// 出国目标：国家和城市。对话里的机构、手续、地名和习惯按这里来。
Future<void> editTargetPlace(BuildContext context) async {
  final s = appOf(context, listen: false).settings;
  var country = s.targetCountry;
  final city = TextEditingController(text: s.targetCity);
  final known = {for (final (en, _) in targetCountries) en};
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => AlertDialog(
        title: const Text('出国目标'),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('对话里的机构、手续、地名和习惯会按这里来：生活场景最明显，面试和工作场景也会提到当地的情况。'),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: known.contains(country) ? country : '',
              isExpanded: true,
              decoration: const InputDecoration(labelText: '国家'),
              items: [
                const DropdownMenuItem(value: '', child: Text('不指定')),
                for (final (en, zh) in targetCountries) DropdownMenuItem(value: en, child: Text('$zh  $en')),
              ],
              onChanged: (v) => setS(() => country = v ?? ''),
            ),
            TextField(controller: city, decoration: const InputDecoration(labelText: '城市（可选，用英文写）', hintText: '例如 Zurich')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存')),
        ],
      ),
    ),
  );
  if (ok == true) {
    s.setSynced('target_country', country);
    s.setSynced('target_city', city.text.trim());
  }
}

/// 显示用：“荷兰 · Utrecht”；没设时为空。
String targetPlaceLabel(String country, String city) =>
    [if (country.isNotEmpty) countryLabel(country), if (city.trim().isNotEmpty) city.trim()].join(' · ');
