/// 出国目标国家：英文名（写进对话提示）和中文名（界面显示）。
const targetCountries = <(String, String)>[
  ('Netherlands', '荷兰'),
  ('United Kingdom', '英国'),
  ('United States', '美国'),
  ('Germany', '德国'),
  ('Switzerland', '瑞士'),
  ('Canada', '加拿大'),
  ('Australia', '澳大利亚'),
  ('France', '法国'),
  ('Austria', '奥地利'),
  ('Sweden', '瑞典'),
  ('Norway', '挪威'),
  ('Denmark', '丹麦'),
  ('Finland', '芬兰'),
  ('Belgium', '比利时'),
  ('Italy', '意大利'),
  ('Spain', '西班牙'),
  ('New Zealand', '新西兰'),
  ('Singapore', '新加坡'),
  ('Japan', '日本'),
];

/// 国家的中文名；不在列表里的原样返回。
String countryLabel(String english) {
  for (final (en, zh) in targetCountries) {
    if (en == english) return zh;
  }
  return english;
}
