-- ==============================================================
-- خزنة الألوان (Color Vault) — مزامنة كاملة + Realtime
-- ==============================================================
-- يستهدف جدولين جديدين مطابقين لبنية Hive الحالية:
--   • color_vault_items    ← صندوق Hive: color_vault
--   • color_vault_versions ← صندوق Hive: color_versions
--
-- ملاحظات تصميم:
--   • sync_id هو المفتاح الأساسي (TEXT) — مفاتيح Hive محلية
--     (int auto-increment) وتختلف بين الأجهزة، لذلك المعرف المشترك
--     الوحيد بين الأجهزة هو sync_id (UUID يُولَّد على الجهاز).
--   • factory_id لعزل بيانات كل مصنع (مثل باقي جداول النظام).
--   • color_sync_id في الإصدارات يربط الإصدار بلونّه عبر sync_id
--     بدل مفتاح Hive المحلي الذي يختلف بين الأجهزة.
--
-- ⚠️ يُشغَّل مرة واحدة في: Supabase Dashboard → SQL Editor
-- ==============================================================

-- ==============================================================
-- 1) جدول الألوان
-- ==============================================================
CREATE TABLE IF NOT EXISTS public.color_vault_items (
    sync_id                 TEXT PRIMARY KEY,
    factory_id              TEXT NOT NULL,
    name                    TEXT,
    hex                     TEXT,
    rgb                     INTEGER[],
    target_rgb              INTEGER[],
    target_hex              TEXT,
    expected_rgb            INTEGER[],
    expected_hex            TEXT,
    c                       INTEGER,
    m                       INTEGER,
    y                       INTEGER,
    k                       INTEGER,
    white_ink_enabled       BOOLEAN,
    white_percentage        DOUBLE PRECISION,
    latest_version          INTEGER,
    technician_user_id      TEXT,
    technician_name         TEXT,
    technician_email        TEXT,
    department_name         TEXT,
    customer_name           TEXT,
    customer_item_name      TEXT,
    customer_item_code      TEXT,
    tinting_technician_name TEXT,
    created_at              TIMESTAMPTZ,
    updated_at              TIMESTAMPTZ NOT NULL DEFAULT now()
);

COMMENT ON TABLE public.color_vault_items IS 'خزنة الألوان — مزامنة ألوان التصبغ بين أجهزة المصنع';
COMMENT ON COLUMN public.color_vault_items.sync_id IS 'معرف فريد مشترك بين جميع الأجهزة (UUID)';
COMMENT ON COLUMN public.color_vault_items.factory_id IS 'معرف المصنع — أساس عزل البيانات';

CREATE INDEX IF NOT EXISTS idx_color_vault_items_factory_id
    ON public.color_vault_items(factory_id);

-- ==============================================================
-- 2) جدول إصدارات التركيبات
-- ==============================================================
CREATE TABLE IF NOT EXISTS public.color_vault_versions (
    sync_id                 TEXT PRIMARY KEY,
    factory_id              TEXT NOT NULL,
    color_sync_id           TEXT,           -- sync_id اللون الأب في color_vault_items
    c                       INTEGER,
    m                       INTEGER,
    y                       INTEGER,
    k                       INTEGER,
    expected_rgb            INTEGER[],
    expected_hex            TEXT,
    white_ink_enabled       BOOLEAN,
    white_percentage        DOUBLE PRECISION,
    customer_name           TEXT,
    customer_item_name      TEXT,
    customer_item_code      TEXT,
    tinting_technician_name TEXT,
    version                 INTEGER,
    created_at              TIMESTAMPTZ,
    updated_at              TIMESTAMPTZ NOT NULL DEFAULT now()
);

COMMENT ON TABLE public.color_vault_versions IS 'إصدارات تركيبات ألوان الخزنة — لا تُحذف الإصدارات القديمة';
COMMENT ON COLUMN public.color_vault_versions.color_sync_id IS 'sync_id للون الأب في color_vault_items';

CREATE INDEX IF NOT EXISTS idx_color_vault_versions_factory_id
    ON public.color_vault_versions(factory_id);
CREATE INDEX IF NOT EXISTS idx_color_vault_versions_color_sync_id
    ON public.color_vault_versions(color_sync_id);

-- ==============================================================
-- 3) REPLICA IDENTITY FULL — مطلوب لوصول oldRecord كاملة
--    في أحداث DELETE/UPDATE عبر Realtime
-- ==============================================================
ALTER TABLE public.color_vault_items REPLICA IDENTITY FULL;
ALTER TABLE public.color_vault_versions REPLICA IDENTITY FULL;

-- ==============================================================
-- 4) سياسات RLS — عزل كامل حسب المصنع
--    نفس نمط worker_department_transfers: المطابقة عبر
--    public.profiles.factory_id للمالك الحالي (auth.uid()).
--    السماح لجميع عمليات نفس المصنع لأن أي جهاز/فني في المصنع
--    يمكنه حفظ الألوان من شاشة التضريب (حسب سلوك التطبيق الحالي).
-- ==============================================================
ALTER TABLE public.color_vault_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.color_vault_versions ENABLE ROW LEVEL SECURITY;

-- ─── color_vault_items ─────────────────────────────────────────
DROP POLICY IF EXISTS "color_vault_items_select_own_factory" ON public.color_vault_items;
CREATE POLICY "color_vault_items_select_own_factory"
ON public.color_vault_items FOR SELECT
USING (
    factory_id IS NOT NULL AND
    factory_id = (
        SELECT p.factory_id FROM public.profiles p WHERE p.id = auth.uid() LIMIT 1
    )
);

DROP POLICY IF EXISTS "color_vault_items_insert_own_factory" ON public.color_vault_items;
CREATE POLICY "color_vault_items_insert_own_factory"
ON public.color_vault_items FOR INSERT
WITH CHECK (
    factory_id IS NOT NULL AND
    factory_id = (
        SELECT p.factory_id FROM public.profiles p WHERE p.id = auth.uid() LIMIT 1
    )
);

DROP POLICY IF EXISTS "color_vault_items_update_own_factory" ON public.color_vault_items;
CREATE POLICY "color_vault_items_update_own_factory"
ON public.color_vault_items FOR UPDATE
USING (
    factory_id IS NOT NULL AND
    factory_id = (
        SELECT p.factory_id FROM public.profiles p WHERE p.id = auth.uid() LIMIT 1
    )
)
WITH CHECK (
    factory_id IS NOT NULL AND
    factory_id = (
        SELECT p.factory_id FROM public.profiles p WHERE p.id = auth.uid() LIMIT 1
    )
);

DROP POLICY IF EXISTS "color_vault_items_delete_own_factory" ON public.color_vault_items;
CREATE POLICY "color_vault_items_delete_own_factory"
ON public.color_vault_items FOR DELETE
USING (
    factory_id IS NOT NULL AND
    factory_id = (
        SELECT p.factory_id FROM public.profiles p WHERE p.id = auth.uid() LIMIT 1
    )
);

-- ─── color_vault_versions ──────────────────────────────────────
DROP POLICY IF EXISTS "color_vault_versions_select_own_factory" ON public.color_vault_versions;
CREATE POLICY "color_vault_versions_select_own_factory"
ON public.color_vault_versions FOR SELECT
USING (
    factory_id IS NOT NULL AND
    factory_id = (
        SELECT p.factory_id FROM public.profiles p WHERE p.id = auth.uid() LIMIT 1
    )
);

DROP POLICY IF EXISTS "color_vault_versions_insert_own_factory" ON public.color_vault_versions;
CREATE POLICY "color_vault_versions_insert_own_factory"
ON public.color_vault_versions FOR INSERT
WITH CHECK (
    factory_id IS NOT NULL AND
    factory_id = (
        SELECT p.factory_id FROM public.profiles p WHERE p.id = auth.uid() LIMIT 1
    )
);

DROP POLICY IF EXISTS "color_vault_versions_update_own_factory" ON public.color_vault_versions;
CREATE POLICY "color_vault_versions_update_own_factory"
ON public.color_vault_versions FOR UPDATE
USING (
    factory_id IS NOT NULL AND
    factory_id = (
        SELECT p.factory_id FROM public.profiles p WHERE p.id = auth.uid() LIMIT 1
    )
)
WITH CHECK (
    factory_id IS NOT NULL AND
    factory_id = (
        SELECT p.factory_id FROM public.profiles p WHERE p.id = auth.uid() LIMIT 1
    )
);

DROP POLICY IF EXISTS "color_vault_versions_delete_own_factory" ON public.color_vault_versions;
CREATE POLICY "color_vault_versions_delete_own_factory"
ON public.color_vault_versions FOR DELETE
USING (
    factory_id IS NOT NULL AND
    factory_id = (
        SELECT p.factory_id FROM public.profiles p WHERE p.id = auth.uid() LIMIT 1
    )
);

-- ==============================================================
-- 5) تفعيل Realtime (بأمان — لا يفشل إن كان مضافاً مسبقاً)
-- ==============================================================
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime'
      AND schemaname = 'public'
      AND tablename = 'color_vault_items'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.color_vault_items;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime'
      AND schemaname = 'public'
      AND tablename = 'color_vault_versions'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.color_vault_versions;
  END IF;
END $$;

-- ✅ للتحقق بعد التنفيذ:
-- SELECT tablename FROM pg_publication_tables
-- WHERE pubname = 'supabase_realtime'
--   AND tablename IN ('color_vault_items','color_vault_versions');
