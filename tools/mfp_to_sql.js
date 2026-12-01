// One-off: turn a MyFitnessPal printable-diary extract (private/mfp_export.json) into SQL for the Supabase SQL Editor.
// Usage: node tools/mfp_to_sql.js private/mfp_export.json private/mfp_import.sql
// Re-running the SQL is safe: earlier imported rows are replaced, and days you already logged in the app are skipped.
const fs = require("fs");
const [inp, out] = process.argv.slice(2);
const { food, exercise } = JSON.parse(fs.readFileSync(inp, "utf8"));
const q = s => s == null ? "null" : "'" + String(s).replace(/'/g, "''") + "'";
const n = s => { if (s == null) return "null"; const t = String(s).replace(/,/g, "").replace(/[a-z]+$/i, "").trim(); return t === "" || t === "--" || isNaN(+t) ? "null" : String(+t); };

function split(full) {
  const m = full.match(/^(.*), (\d[\d.,]*\s*.*)$/);
  let name = m ? m[1] : full, amount = m ? m[2] : null;
  const b = name.indexOf(" - ");
  if (b > 0) {
    const brand = name.slice(0, b).trim(), item = name.slice(b + 3).trim();
    name = item.toLowerCase().includes(brand.toLowerCase()) || brand.toLowerCase().includes(item.toLowerCase()) ? item : `${item} (${brand})`;
  }
  const g = amount && amount.match(/^([\d.]+)\s*(g|gram|grams|gram\(s\)|ml)$/i);
  return { name, amount, grams: g ? +g[1] : null };
}

const rows = food.map((r, i) => {
  const [date, meal, full, kcal, carbs, fat, protein, , sodium, sugar, fiber] = r;
  const s = split(full);
  return `(${q(date)},${q(meal.toLowerCase())},${q(s.name)},${q(s.amount)},${s.grams == null ? "null" : s.grams},${n(kcal)},${n(protein)},${n(carbs)},${n(fat)},${n(fiber)},${n(sugar)},${n(sodium)},${i})`;
});

const TYPES = [[/run|jog/i, "run"], [/cycl|bik/i, "cycling"], [/walk/i, "walk"], [/swim/i, "swim"], [/weight|strength/i, "weights"]];
const ex = exercise.filter(e => !/calorie adjustment/i.test(e[1])).map(e => {
  const type = (TYPES.find(t => t[0].test(e[1])) || [0, "other"])[1];
  return `(${q(e[0])},${q(type)},${n(e[3])},${n(e[2])})`;
});

const sql = `-- MyFitnessPal import: ${food.length} food rows over ${new Set(food.map(r => r[0])).size} days, ${ex.length} workouts.
-- Safe to run more than once. Days you already logged in Fitness Tracker are skipped.
delete from public.diary_entries where source = 'mfp';
insert into public.diary_entries (user_id, date, meal, name, amount_label, grams, kcal, protein, carbs, fat, fibre, sugar, sodium_mg, source, created_at)
select p.user_id, v.d::date, v.meal, v.name, v.amount, v.grams::numeric, coalesce(v.kcal::numeric, 0), coalesce(v.protein::numeric, 0),
       coalesce(v.carbs::numeric, 0), coalesce(v.fat::numeric, 0), v.fibre::numeric, v.sugar::numeric, v.sodium::numeric, 'mfp',
       v.d::date + time '12:00' + v.ord * interval '1 second'
from (select user_id from public.profiles limit 1) p,
(values
${rows.join(",\n")}
) as v(d, meal, name, amount, grams, kcal, protein, carbs, fat, fibre, sugar, sodium, ord)
where not exists (select 1 from public.diary_entries e where e.user_id = p.user_id and e.date = v.d::date and coalesce(e.source, '') <> 'mfp');

delete from public.workouts where notes = 'Imported from MyFitnessPal';
${ex.length ? `insert into public.workouts (user_id, date, type, minutes, kcal, notes)
select p.user_id, v.d::date, v.type, v.minutes::int, v.kcal::int, 'Imported from MyFitnessPal'
from (select user_id from public.profiles limit 1) p,
(values
${ex.join(",\n")}
) as v(d, type, minutes, kcal)
where not exists (select 1 from public.workouts w where w.user_id = p.user_id and w.date = v.d::date and coalesce(w.notes, '') <> 'Imported from MyFitnessPal');` : ""}

select (select count(*) from public.diary_entries where source = 'mfp') as food_rows,
       (select count(distinct date) from public.diary_entries where source = 'mfp') as days,
       (select count(*) from public.workouts where notes = 'Imported from MyFitnessPal') as workouts;
`;
fs.writeFileSync(out, sql);
console.log(`food ${food.length}, days ${new Set(food.map(r => r[0])).size}, workouts ${ex.length}`);
