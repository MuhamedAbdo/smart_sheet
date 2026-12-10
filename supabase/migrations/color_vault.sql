-- color_vault migration (manual apply)
create table if not exists color_vault (
  id uuid primary key default gen_random_uuid(),
  department_id uuid not null,
  name text not null,
  target_hex text not null,
  target_rgb int[] not null,
  created_by uuid not null,
  created_at timestamptz default now()
);
create table if not exists color_formula_versions (
  id uuid primary key default gen_random_uuid(),
  color_id uuid references color_vault(id) on delete cascade,
  c int not null, m int not null, y int not null, k int not null,
  expected_hex text,
  delta_e double precision,
  created_by uuid not null,
  created_at timestamptz default now()
);
alter table color_vault enable row level security;
alter table color_formula_versions enable row level security;
-- RLS policies to be aligned with existing department isolation.