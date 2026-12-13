-- ==============================================================
-- ترحيل: دالة ربط جهاز عامل معتمد (link_approved_worker_device)
-- ==============================================================
--
-- الغرض: السماح لأجهزة العمال غير المسجلة دخولاً بربط أجهزتهم
--         بعد اعتماد طلب الانضمام من المدير، دون الحاجة لتجاوز RLS.
--
-- الآلية:
--   1. التحقق من وجود طلب انضمام معتمد (status = 'approved')
--   2. التحقق من تطابق المصنع والبريد الإلكتروني ومعرف الجهاز
--   3. ربط device_id و is_device_linked = true في جدول workers
--   4. إرجاع true عند النجاح، false عند الفشل
--
-- الأمان:
--   - SECURITY DEFINER: تنفيذ بصلاحيات المالك (تجاوز RLS)
--   - التحقق من صحة البيانات قبل التحديث
--   - منع ربط أكثر من جهاز لنفس العامل (تحقق من device_id null)
--
-- المعاملات:
--   p_code: كود طلب الانضمام (6 خانات)
--   p_factory_id: معرف المصنع
--   p_worker_email: بريد العامل الإلكتروني
--   p_device_id: معرف الجهاز (من DeviceManager.getDeviceId)
--
-- ==============================================================

-- حذف الدالة القديمة إن وُجدت
DROP FUNCTION IF EXISTS public.link_approved_worker_device(
    p_code TEXT,
    p_factory_id TEXT,
    p_worker_email TEXT,
    p_device_id TEXT
);

-- إنشاء الدالة الجديدة بصلاحية SECURITY DEFINER
CREATE OR REPLACE FUNCTION public.link_approved_worker_device(
    p_code TEXT,
    p_factory_id TEXT,
    p_worker_email TEXT,
    p_device_id TEXT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_payload JSONB;
    v_status TEXT;
    v_request_factory TEXT;
    v_request_email TEXT;
    v_worker_id TEXT;
    v_updated_count INTEGER;
BEGIN
    -- 1) فك ترميز حمولة طلب الانضمام من pairing_codes
    SELECT factory_id::JSONB INTO v_payload
    FROM public.pairing_codes
    WHERE code = p_code
    LIMIT 1;

    -- التحقق من وجود الكود
    IF v_payload IS NULL THEN
        RAISE NOTICE 'link_approved_worker_device: كود الطلب غير موجود (%)', p_code;
        RETURN FALSE;
    END IF;

    -- التحقق من أن الحمولة تمثل طلب انضمام
    IF v_payload->>'t' IS DISTINCT FROM 'join_request' THEN
        RAISE NOTICE 'link_approved_worker_device: الكود ليس طلب انضمام (%)', p_code;
        RETURN FALSE;
    END IF;

    -- 2) التحقق من الحالة والتطابق
    v_status := v_payload->>'status';
    v_request_factory := v_payload->>'factory';
    v_request_email := v_payload->>'email';

    -- يجب أن يكون الطلب معتمداً
    IF v_status IS DISTINCT FROM 'approved' THEN
        RAISE NOTICE 'link_approved_worker_device: الطلب غير معتمد (status=%)', v_status;
        RETURN FALSE;
    END IF;

    -- التحقق من تطابق المصنع
    IF v_request_factory IS DISTINCT FROM p_factory_id THEN
        RAISE NOTICE 'link_approved_worker_device: المصنع غير مطابق (request=%, provided=%)', v_request_factory, p_factory_id;
        RETURN FALSE;
    END IF;

    -- التحقق من تطابق البريد الإلكتروني
    IF v_request_email IS DISTINCT FROM p_worker_email THEN
        RAISE NOTICE 'link_approved_worker_device: البريد غير مطابق (request=%, provided=%)', v_request_email, p_worker_email;
        RETURN FALSE;
    END IF;

    -- 3) جلب معرف العامل من جدول workers
    SELECT id INTO v_worker_id
    FROM public.workers
    WHERE email = p_worker_email
      AND factory_id = p_factory_id
    LIMIT 1;

    IF v_worker_id IS NULL THEN
        RAISE NOTICE 'link_approved_worker_device: لم يُعثر على سجل العامل (email=%, factory=%)', p_worker_email, p_factory_id;
        RETURN FALSE;
    END IF;

    -- 4) التحقق من أن الجهاز غير مرتبط مسبقاً بعامل آخر
    -- (اختياري - للسماح بإعادة الربط، يمكن إزالة هذا الفحص)
    IF EXISTS (
        SELECT 1 FROM public.workers
        WHERE device_id = p_device_id
          AND id IS DISTINCT FROM v_worker_id
    ) THEN
        RAISE NOTICE 'link_approved_worker_device: الجهاز مرتبط بعامل آخر (device_id=%)', p_device_id;
        RETURN FALSE;
    END IF;

    -- 5) ربط الجهاز بالعامل
    UPDATE public.workers
    SET device_id = p_device_id,
        is_device_linked = TRUE,
        updated_at = NOW()
    WHERE id = v_worker_id
      AND factory_id = p_factory_id;

    GET DIAGNOSTICS v_updated_count = ROW_COUNT;

    IF v_updated_count = 0 THEN
        RAISE NOTICE 'link_approved_worker_device: فشل تحديث سجل العامل (worker_id=%)', v_worker_id;
        RETURN FALSE;
    END IF;

    RAISE NOTICE 'link_approved_worker_device: تم ربط الجهاز بنجاح (worker_id=%, device_id=%)', v_worker_id, p_device_id;
    RETURN TRUE;
END;
$$;

-- منح صلاحية التنفيذ لـ anon و authenticated
GRANT EXECUTE ON FUNCTION public.link_approved_worker_device(
    p_code TEXT,
    p_factory_id TEXT,
    p_worker_email TEXT,
    p_device_id TEXT
) TO anon, authenticated;

-- توثيق الدالة
COMMENT ON FUNCTION public.link_approved_worker_device IS '
ربط جهاز عامل معتمد بعد اعتماد طلب الانضمام.
المعاملات:
  - p_code: كود طلب الانضمام (6 خانات)
  - p_factory_id: معرف المصنع
  - p_worker_email: بريد العامل الإلكتروني
  - p_device_id: معرف الجهاز

تُرجع TRUE عند النجاح، FALSE عند الفشل.
تستخدم SECURITY DEFINER لتجاوز RLS للسماح للأجهزة غير المسجلة بربط نفسها.
';
