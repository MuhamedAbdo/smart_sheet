-- ==============================================================
-- ترحيل: إضافة حالة الإنهاء وسجل انتقالات الأقسام لجدول workers
-- ==============================================================

-- أعمدة جديدة في جدول workers (جميعها افتراضية للحفاظ على السجلات القديمة)
ALTER TABLE public.workers
ADD COLUMN IF NOT EXISTS status TEXT DEFAULT 'active',
ADD COLUMN IF NOT EXISTS terminated_at TIMESTAMPTZ,
ADD COLUMN IF NOT EXISTS terminated_reason TEXT,
ADD COLUMN IF NOT EXISTS terminated_by TEXT,
ADD COLUMN IF NOT EXISTS previous_department TEXT,
ADD COLUMN IF NOT EXISTS transfer_history JSONB DEFAULT '[]'::jsonb;

-- توثيق الأعمدة
COMMENT ON COLUMN public.workers.status IS 'حالة العامل: active | terminated';
COMMENT ON COLUMN public.workers.terminated_at IS 'تاريخ ووقت إنهاء الخدمة';
COMMENT ON COLUMN public.workers.terminated_reason IS 'سبب إنهاء الخدمة';
COMMENT ON COLUMN public.workers.terminated_by IS 'الموظف الذي نفذ إنهاء الخدمة (بريد إلكتروني أو معرف)';
COMMENT ON COLUMN public.workers.previous_department IS 'القسم السابق قبل آخر عملية نقل أو إنهاء';
COMMENT ON COLUMN public.workers.transfer_history IS 'سجل انتقالات الأقسام والإنهاء وإعادة التعيين بصيغة JSONB';

-- فهرس لتسريع تصفية العمال حسب الحالة والمصنع
CREATE INDEX IF NOT EXISTS idx_workers_status_factory_id ON public.workers(status, factory_id);
CREATE INDEX IF NOT EXISTS idx_workers_department_status ON public.workers(department, status);

-- ==============================================================
-- جدول توثيق انتقالات الأقسام والإنهاء وإعادة التعيين
-- ==============================================================

CREATE TABLE IF NOT EXISTS public.worker_department_transfers (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    worker_id TEXT NOT NULL REFERENCES public.workers(sync_id) ON DELETE CASCADE,
    factory_id TEXT,
    from_department TEXT,
    to_department TEXT,
    transferred_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    transferred_by TEXT,
    reason TEXT,
    action_type TEXT NOT NULL, -- 'transfer' | 'terminate' | 'reinstate'
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now())
);

-- توثيق الجدول والأعمدة
COMMENT ON TABLE public.worker_department_transfers IS 'توثيق عمليات نقل الأقسام، إنهاء الخدمة، وإعادة التعيين للعمال';
COMMENT ON COLUMN public.worker_department_transfers.worker_id IS 'معرف العامل (مرتبط بـ sync_id في جدول workers)';
COMMENT ON COLUMN public.worker_department_transfers.factory_id IS 'معرف المصنع';
COMMENT ON COLUMN public.worker_department_transfers.from_department IS 'القسم المنقول منه';
COMMENT ON COLUMN public.worker_department_transfers.to_department IS 'القسم المنقل إليه (أو null في حال الإنهاء)';
COMMENT ON COLUMN public.worker_department_transfers.transferred_at IS 'تاريخ ووقت تنفيذ العملية';
COMMENT ON COLUMN public.worker_department_transfers.transferred_by IS 'الموظف الذي نفذ العملية';
COMMENT ON COLUMN public.worker_department_transfers.reason IS 'سبب العملية';
COMMENT ON COLUMN public.worker_department_transfers.action IS 'نوع العملية: transfer | terminate | reinstate';

-- فهارس للبحث والتقارير
CREATE INDEX IF NOT EXISTS idx_worker_department_transfers_worker_id ON public.worker_department_transfers(worker_id);
CREATE INDEX IF NOT EXISTS idx_worker_department_transfers_factory_id ON public.worker_department_transfers(factory_id);
CREATE INDEX IF NOT EXISTS idx_worker_department_transfers_action_type ON public.worker_department_transfers(action_type);
CREATE INDEX IF NOT EXISTS idx_worker_department_transfers_transferred_at ON public.worker_department_transfers(transferred_at DESC);

-- تفعيل سياسات الأمان على مستوى الصفوف (RLS)
ALTER TABLE public.worker_department_transfers ENABLE ROW LEVEL SECURITY;

-- سياسة القراءة: موظفو نفس المصنع يمكنهم الاطلاع على انتقالات عمال مصنعهم
DROP POLICY IF EXISTS "Allow read access to worker_department_transfers" ON public.worker_department_transfers;
CREATE POLICY "Allow read access to worker_department_transfers"
ON public.worker_department_transfers FOR SELECT
USING (
    factory_id IS NOT NULL AND
    factory_id = (
        SELECT p.factory_id FROM public.profiles p WHERE p.id = auth.uid() LIMIT 1
    )
);

-- سياسة الكتابة: Admin / HR فقط في نفس المصنع
DROP POLICY IF EXISTS "Allow insert access to worker_department_transfers" ON public.worker_department_transfers;
CREATE POLICY "Allow insert access to worker_department_transfers"
ON public.worker_department_transfers FOR INSERT
WITH CHECK (
    factory_id IS NOT NULL AND
    factory_id = (
        SELECT p.factory_id FROM public.profiles p WHERE p.id = auth.uid() LIMIT 1
    ) AND (
        (SELECT p.role FROM public.profiles p WHERE p.id = auth.uid() LIMIT 1) IN ('admin', 'hr')
        OR auth.uid() IN (
            SELECT id FROM public.profiles WHERE role = 'super_admin'
        )
    )
);

DROP POLICY IF EXISTS "Allow update access to worker_department_transfers" ON public.worker_department_transfers;
CREATE POLICY "Allow update access to worker_department_transfers"
ON public.worker_department_transfers FOR UPDATE
USING (
    factory_id IS NOT NULL AND
    factory_id = (
        SELECT p.factory_id FROM public.profiles p WHERE p.id = auth.uid() LIMIT 1
    ) AND (
        (SELECT p.role FROM public.profiles p WHERE p.id = auth.uid() LIMIT 1) IN ('admin', 'hr')
        OR auth.uid() IN (
            SELECT id FROM public.profiles WHERE role = 'super_admin'
        )
    )
);

DROP POLICY IF EXISTS "Allow delete access to worker_department_transfers" ON public.worker_department_transfers;
CREATE POLICY "Allow delete access to worker_department_transfers"
ON public.worker_department_transfers FOR DELETE
USING (
    factory_id IS NOT NULL AND
    factory_id = (
        SELECT p.factory_id FROM public.profiles p WHERE p.id = auth.uid() LIMIT 1
    ) AND (
        (SELECT p.role FROM public.profiles p WHERE p.id = auth.uid() LIMIT 1) IN ('admin', 'hr')
        OR auth.uid() IN (
            SELECT id FROM public.profiles WHERE role = 'super_admin'
        )
    )
);

ALTER PUBLICATION supabase_realtime ADD TABLE public.worker_department_transfers;
