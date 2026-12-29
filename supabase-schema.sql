-- ============================================================
--  دُنگ صبحانه — Supabase schema (PostgreSQL)
--  محل اجرا: Supabase Dashboard → SQL Editor → New query → Run
--
--  مدل امنیتی (ساده و بدون نیاز به ایمیل/ثبت‌نام):
--   • خواندن (SELECT): هر کس با «کد اتاق» (هدر x-group-code) و کلید عمومی
--     می‌تواند بخواند → همین چیز «لینک نمایشی زنده» را ممکن می‌کند.
--   • نوشتن (INSERT/UPDATE/DELETE): فقط با «رمز ویرایش» (PIN) که در تنظیمات
--     اپ وارد می‌شود (هدر x-admin-pin). رمز با pgcrypto به‌صورت bcrypt در
--     جدول groups.admin_pass_hash نگه داشته می‌شود و در هیچ SELECTی برنمی‌گردد.
--
--  ⚠️ دو کار قبل از اجرا:
--   ۱) کد اتاق را عوض کن (همان که در تنظیمات اپ می‌زنی؛ یک رشتهٔ طولانی).
--   ۲) رمز ویرایش را عوض کن (همان که در تنظیمات اپ در «رمز ویرایش ابری» می‌زنی).
-- ============================================================

create extension if not exists pgcrypto;

-- ۱) گروه‌ها (اتاق‌ها) — کلید همان «کد اتاق» است
create table if not exists public.groups (
  code text primary key,
  name text not null default 'دُنگ صبحانه',
  buyer_id text,                       -- شناسهٔ مسئول خرید (برای همگام‌سازی نقش‌ها)
  admin_pass_hash text,                -- bcrypt hash رمز ویرایش ابری — هرگز به کلاینت برنمی‌گردد
  updated_at timestamptz not null default now()
);
-- اگر جدول groups از قبل بدون ستون admin_pass_hash ساخته شده بود:
alter table public.groups add column if not exists admin_pass_hash text;

-- ۰) ساخت نمونهٔ اتاق (کد را عوض کن یا اگر قبلاً ساخته‌ای این خط را رد کن)
insert into public.groups (code, name)
values ('sobhaneh-CHANGE-ME', 'دُنگ صبحانه')
on conflict (code) do nothing;

-- ۲) اعضا
create table if not exists public.members (
  id text primary key,
  group_code text not null references public.groups(code) on delete cascade,
  name text not null,
  is_buyer boolean not null default false,
  is_operator boolean not null default false,
  active boolean not null default true,
  deleted boolean not null default false,
  sort int not null default 0,
  updated_at timestamptz not null default now()
);
create index if not exists members_group_idx on public.members(group_code);

-- ۳) اقلام عددی (مصرفی) — مثل تخم‌مرغ
create table if not exists public.items (
  id text primary key,
  group_code text not null references public.groups(code) on delete cascade,
  name text not null,
  deleted boolean not null default false,
  updated_at timestamptz not null default now()
);
create index if not exists items_group_idx on public.items(group_code);

-- ۴) خریدها
--    split_type: 'shared' (مشترک/مساوی بین participant_ids) یا 'unit' (عددی/مصرفی برای item_id)
create table if not exists public.purchases (
  id text primary key,
  group_code text not null references public.groups(code) on delete cascade,
  date date not null,
  item_name text not null,
  category text not null default '',
  amount bigint not null check (amount >= 0),
  qty numeric,
  split_type text not null default 'shared' check (split_type in ('shared', 'unit')),
  item_id text,
  payer_id text not null,
  participant_ids jsonb not null default '[]'::jsonb,
  deleted boolean not null default false,
  updated_at timestamptz not null default now()
);
create index if not exists purchases_group_idx on public.purchases(group_code);
create index if not exists purchases_group_date_idx on public.purchases(group_code, date);

-- ۵) مصرف عددی — تعداد خورده‌شدهٔ هر عضو از هر قلم در هر ماه (month مثل '1405-10')
create table if not exists public.consumptions (
  id text primary key,
  group_code text not null references public.groups(code) on delete cascade,
  month text not null,
  item_id text not null,
  member_id text not null,
  qty numeric not null default 0,
  updated_at timestamptz not null default now()
);
create index if not exists consumptions_group_idx on public.consumptions(group_code);

-- ۵.۵) ثبت مصرف روزانه — تعداد خورده‌شدهٔ هر عضو در هر روز برای هر قلم عددی
--      counts یک شیء JSON است: { "m_member_1": 4, "m_member_2": 1, "__guest__": 2 }
create table if not exists public.daily_logs (
  id text primary key,
  group_code text not null references public.groups(code) on delete cascade,
  date date not null,
  item_id text not null,
  counts jsonb not null default '{}'::jsonb,
  note text not null default '',
  deleted boolean not null default false,
  updated_at timestamptz not null default now()
);
create index if not exists daily_logs_group_idx on public.daily_logs(group_code);
create index if not exists daily_logs_group_date_idx on public.daily_logs(group_code, date);

-- ۵.۶) تسویه‌ها — آرشیو بازه‌های تسویه‌شدهٔ دلخواه (هفتگی / ۱۰ روزه / ۲۰ روزه / ماهانه / دلخواه)
--      payload شامل memberShares، memberPaid، memberNet، memberNames، guestInfo، pendingTotal و note است
create table if not exists public.settlements (
  id text primary key,
  group_code text not null references public.groups(code) on delete cascade,
  label text not null default '',
  start_date date not null,
  end_date date not null,
  settled_at timestamptz not null default now(),
  total_spent bigint not null default 0,
  payload jsonb not null default '{}'::jsonb,
  deleted boolean not null default false,
  updated_at timestamptz not null default now()
);
create index if not exists settlements_group_idx on public.settlements(group_code);

-- ------------------------------------------------------------
-- توابع کمکی: خواندن هدرهای درخواست و بررسی رمز ویرایش
-- ------------------------------------------------------------
create or replace function public.request_group_code()
returns text
language sql
stable
as $$
  select coalesce(
    nullif(current_setting('request.headers', true), '')::jsonb ->> 'x-group-code',
    ''
  )
$$;

create or replace function public.request_admin_pin()
returns text
language sql
stable
as $$
  select coalesce(
    nullif(current_setting('request.headers', true), '')::jsonb ->> 'x-admin-pin',
    ''
  )
$$;

-- true فقط اگر رمز ارسال‌شده با هش bcrypt ذخیره‌شدهٔ همان اتاق بخواند
create or replace function public.check_admin_pin(p_room text, p_pin text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.groups g
    where g.code = p_room
      and g.admin_pass_hash is not null
      and g.admin_pass_hash <> ''
      and coalesce(p_pin, '') <> ''
      and crypt(p_pin, g.admin_pass_hash) = g.admin_pass_hash
  )
$$;

-- ست‌کردن/عوض‌کردن رمز ویرایش از داخل SQL Editor (دستی، با دسترسی مالک پروژه):
--   update public.groups
--   set admin_pass_hash = crypt('MY-NEW-PIN', gen_salt('bf'))
--   where code = 'sobhaneh-CHANGE-ME';

-- ------------------------------------------------------------
-- امنیت سطح ردیف (RLS)
--   SELECT  → anon, authenticated  (فقط با کد اتاق درست)
--   نوشتن   → فقط با رمز ویرایش درست در هدر x-admin-pin (بدون نیاز به Auth)
-- ------------------------------------------------------------
alter table public.groups enable row level security;
alter table public.members enable row level security;
alter table public.items enable row level security;
alter table public.purchases enable row level security;
alter table public.consumptions enable row level security;
alter table public.daily_logs enable row level security;
alter table public.settlements enable row level security;

-- ستون هش رمز هرگز نباید به کلاینت برگردد → به‌جای «select *» روی groups
-- یک View عمومی می‌سازیم یا با GRANT ستون‌ها را محدود می‌کنیم.
revoke all on public.groups from anon, authenticated;
grant select (code, name, buyer_id, updated_at) on public.groups to anon, authenticated;
grant insert, update, delete on public.groups to anon, authenticated;

-- groups: خواندن با کد اتاق (بدون دیدن admin_pass_hash)
drop policy if exists "groups read by code" on public.groups;
create policy "groups read by code" on public.groups
  for select to anon, authenticated
  using (code = public.request_group_code() and code <> '');

drop policy if exists "groups insert admin" on public.groups;
create policy "groups insert admin" on public.groups
  for insert to anon, authenticated
  with check (
    code = public.request_group_code() and code <> ''
    and public.check_admin_pin(code, public.request_admin_pin())
  );

drop policy if exists "groups update admin" on public.groups;
create policy "groups update admin" on public.groups
  for update to anon, authenticated
  using (
    code = public.request_group_code() and code <> ''
    and public.check_admin_pin(code, public.request_admin_pin())
  )
  with check (
    code = public.request_group_code() and code <> ''
    and public.check_admin_pin(code, public.request_admin_pin())
  );

-- بقیهٔ جدول‌ها: الگوی یکسان
do $$
declare
  t text;
begin
  foreach t in array array['members', 'items', 'purchases', 'consumptions', 'daily_logs', 'settlements'] loop
    execute format('drop policy if exists "%s read by code" on public.%I', t, t);
    execute format(
      'create policy "%s read by code" on public.%I for select to anon, authenticated ' ||
      'using (group_code = public.request_group_code() and group_code <> '''')', t, t);

    execute format('drop policy if exists "%s insert admin" on public.%I', t, t);
    execute format(
      'create policy "%s insert admin" on public.%I for insert to anon, authenticated ' ||
      'with check (group_code = public.request_group_code() and group_code <> '''' ' ||
      'and public.check_admin_pin(group_code, public.request_admin_pin()))', t, t);

    execute format('drop policy if exists "%s update admin" on public.%I', t, t);
    execute format(
      'create policy "%s update admin" on public.%I for update to anon, authenticated ' ||
      'using (group_code = public.request_group_code() and group_code <> '''' ' ||
      'and public.check_admin_pin(group_code, public.request_admin_pin())) ' ||
      'with check (group_code = public.request_group_code() and group_code <> '''' ' ||
      'and public.check_admin_pin(group_code, public.request_admin_pin()))', t, t);

    execute format('drop policy if exists "%s delete admin" on public.%I', t, t);
    execute format(
      'create policy "%s delete admin" on public.%I for delete to anon, authenticated ' ||
      'using (group_code = public.request_group_code() and group_code <> '''' ' ||
      'and public.check_admin_pin(group_code, public.request_admin_pin()))', t, t);

    execute format('grant select, insert, update, delete on public.%I to anon, authenticated', t);
  end loop;
end $$;

-- ============================================================
-- قدم بعدی: رمز ویرایش اتاق را ست کن (همان که در تنظیمات اپ می‌زنی).
--   update public.groups
--   set admin_pass_hash = crypt('MY-PIN', gen_salt('bf'))
--   where code = 'sobhaneh-CHANGE-ME';
-- سپس در اپ: تنظیمات → همگام‌سازی آنلاین → URL + Anon Key + کد اتاق + رمز ویرایش ابری.
--
-- نکتهٔ اختیاری (اگر روزی خواستی امنیت قوی‌تر با حساب کاربری):
-- می‌توانی به‌جای رمز، Supabase Auth (Email/Password) را فعال کنی و در سیاست‌ها
-- به‌جای public.check_admin_pin(...) شرط auth.role() = 'authenticated' بگذاری.
-- برای استفادهٔ تیمی سریع، همان رمز ویرایش بالا کافی و ساده‌تر است.
--
-- ⚠️ محدودیت ذاتی کلید anon: هر کس کد اتاق + کلید عمومی را داشته باشد می‌تواند
-- داده‌های همان اتاق را بخواند. کد اتاق را طولانی و غیرقابل‌حدس انتخاب کن.
-- رمز ویرایش را هم کوتاه و حدسی نگذار (۴ رقم ساده قابل حدس است).
-- ============================================================
