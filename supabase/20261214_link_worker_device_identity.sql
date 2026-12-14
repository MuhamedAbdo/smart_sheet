-- ==============================================================
-- ترحيل: هوية جهاز العامل (Anonymous Auth) + ربط خادمي ذرّي
-- ==============================================================
--
-- ⚠️ هذا الملف يجب تطبيقه يدويًا في Supabase SQL Editor،
--    كما يجب تفعيل Anonymous Auth من:
--    Authentication > Providers > Anonymous Auth
--    بدون هاتين الخطوتين لن تعمل هوية جهاز العامل.
--
-- الغرض:
--   بعد موافقة مدير المصنع على طلب انضمام عامل (جهاز موبايل/ويندوز
--   بلا حساب بريد إلكتروني)، يحصل الجهاز على جلسة Supabase مجهولة
--   (auth.uid)، ثم تستدعي هذه الدالة لربط:
--     auth.uid() ↔ workers (device_id/is_device_linked)
--     auth.uid() ↔ profiles (factory_id من الطلب المعتمد نفسه،
--                              role = 'employee' فقط، status = 'active')
--   كل ذلك في معاملة واحدة (SECURITY DEFINER) مع استهلاك طلب
--   الانضمام مرة واحدة.
--
-- الأمان:
--   - تتطلب جلسة صالحة: مجهولة (is_anonymous) أو مسجلة ببريد العامل
--     نفسه الموجود في الطلب المعتمد.
--   - المصنع والبريد والجهاز تُشتق من حمولة الطلب في pairing_codes
--     (الموافقة عليها من المدير)، ولا يختارها العميل بحرية؛ أي قيمة
--     واردة مخالفة تُرفض.
--   - جهاز الطلب (device_id في الحمولة) يجب أن يطابق الجهاز المتصل.
--   - استهلاك مرة واحدة: الطلب المستهلك بـ (uid, device) آخر يُرفض؛
--     إعادة نفس (uid, device) مسموحة (retry idempotent).
--   - لا تمنح أبدًا دور admin/hr؛ تُجبر role على 'employee'.
--   - لا تفتح أي INSERT/UPDATE عام على profiles أو workers.
--   - عند أي استثناء غير متوقع: يُرفع الخطأ ولا يُخفي، مع تراجع ذرّي للمعاملة.
--
-- دالة مرافقة: decide_join_request(code, status)
--   الموافقة/الرفض من الخادم فقط: تتطلب بروفايل admin/hr لنفس مصنع
--   الطلب (أو بريد Super Admin)، ولا تسمح بتغيير قرار نهائي.
--
-- ==============================================================

-- --------------------------------------------------------------
-- 1) ربط جهاز عامل معتمد بهوية الجهاز (Anonymous Auth)
-- --------------------------------------------------------------
DROP FUNCTION IF EXISTS public.link_approved_worker_device(
    TEXT, TEXT, TEXT, TEXT
);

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
    v_uid             UUID := auth.uid();
    v_is_anon         BOOLEAN := COALESCE(auth.jwt()->>'is_anonymous', 'false') = 'true';
    v_jwt_email       TEXT := lower(COALESCE(auth.jwt()->>'email', ''));
    v_payload         JSONB;
    v_status          TEXT;
    v_req_factory     TEXT;
    v_req_email       TEXT;
    v_req_device      TEXT;
    v_consumed_uid    TEXT;
    v_consumed_device TEXT;
    v_device          TEXT;
    v_worker_id        UUID;
    v_existing_factory TEXT;
    v_existing_status  TEXT;
    v_device_linked    BOOLEAN;
BEGIN
    BEGIN
        -- جلسة صالحة إلزامية (لا anon بلا هوية)
        IF v_uid IS NULL THEN
            RETURN FALSE;
        END IF;

        -- قفل صف الطلب لمنع السباق بين جهازين
        SELECT factory_id::jsonb INTO v_payload
        FROM public.pairing_codes
        WHERE code = p_code
        FOR UPDATE;

        IF v_payload IS NULL OR v_payload->>'t' IS DISTINCT FROM 'join_request' THEN
            RETURN FALSE;
        END IF;

        v_status          := v_payload->>'status';
        v_req_factory     := v_payload->>'factory';
        v_req_email       := lower(trim(COALESCE(v_payload->>'email', '')));
        v_req_device      := NULLIF(trim(COALESCE(v_payload->>'device_id', '')), '');
        v_consumed_uid    := NULLIF(v_payload->>'consumed_uid', '');
        v_consumed_device := NULLIF(v_payload->>'consumed_device', '');

        -- الطلب يجب أن يكون معتمدًا من المدير
        IF v_status IS DISTINCT FROM 'approved' THEN
            RETURN FALSE;
        END IF;

        -- المصنع والبريد من الطلب المعتمد فقط؛ الوارد يجب أن يطابقهما
        IF v_req_factory IS DISTINCT FROM p_factory_id THEN
            RETURN FALSE;
        END IF;
        IF v_req_email = '' OR v_req_email IS DISTINCT FROM lower(trim(p_worker_email)) THEN
            RETURN FALSE;
        END IF;

        -- الهوية: مجهولة (جهاز عامل) أو مسجّلة ببريد العامل نفسه
        IF NOT v_is_anon AND v_jwt_email IS DISTINCT FROM v_req_email THEN
            RETURN FALSE;
        END IF;

        -- الجهاز: من الطلب إن وُجد (أجهزة العمال)، وإلا من العميل
        v_device := COALESCE(v_req_device, NULLIF(trim(p_device_id), ''));
        IF v_device IS NULL OR v_device <> trim(p_device_id) THEN
            RETURN FALSE;
        END IF;

        -- استهلاك مرة واحدة (إعادة نفس uid+device = إعادة محاولة مع إعادة التحقق الكامل)
        IF v_consumed_uid IS NOT NULL THEN
            IF v_consumed_uid <> v_uid::text
               OR v_consumed_device IS DISTINCT FROM v_device THEN
                RETURN FALSE;
            END IF;

            -- التحقق من استمرار صلاحية الربط عند إعادة المحاولة
            SELECT w.id, w.factory_id, w.device_id, w.is_device_linked, p.status
            INTO v_worker_id, v_existing_factory, v_device, v_device_linked, v_existing_status
            FROM public.workers w
            JOIN public.profiles p ON p.id = v_uid
            WHERE lower(trim(w.email)) = v_req_email
              AND w.factory_id = v_req_factory;

            IF v_worker_id IS NULL THEN
                RETURN FALSE;
            END IF;

            -- العامل يجب أن يكون في نفس مصنع الطلب (عزل المصانع)
            IF v_existing_factory <> v_req_factory THEN
                RETURN FALSE;
            END IF;

            -- الجهاز يجب أن يطابق الجهاز المسجل للعامل
            IF v_device IS DISTINCT FROM v_consumed_device THEN
                RETURN FALSE;
            END IF;

            -- الربط يجب أن يكون نشطًا (لا إعادة تفعيل ارتباط أُلغي)
            IF NOT v_device_linked THEN
                RETURN FALSE;
            END IF;

            -- الملف يجب أن يكون نشطًا (لا إعادة تفعيل حساب عُطّل عمدًا)
            IF v_existing_status IS DISTINCT FROM 'active' THEN
                RETURN FALSE;
            END IF;

            RETURN TRUE;
        END IF;

        -- لا إعادة ربط uid بمصنع مختلف عن عضويته الحالية (عزل المصانع)
        SELECT factory_id, status INTO v_existing_factory, v_existing_status
        FROM public.profiles
        WHERE id = v_uid;

        IF v_existing_factory IS NOT NULL AND v_existing_factory <> v_req_factory THEN
            RETURN FALSE;
        END IF;

        -- لا تعيد تفعيل بروفايل معطل عمدًا عند إعادة المحاولة
        IF v_existing_factory IS NOT NULL
           AND v_existing_status IS DISTINCT FROM 'active' THEN
            RETURN FALSE;
        END IF;

        -- سجل العامل داخل مصنع الطلب
        SELECT id INTO v_worker_id
        FROM public.workers
        WHERE lower(trim(email)) = v_req_email
          AND factory_id = v_req_factory
        FOR UPDATE;

        IF v_worker_id IS NULL THEN
            RETURN FALSE;
        END IF;

        -- الجهاز غير مربوط بعامل آخر، والعامل غير مربوط بجهاز آخر
        IF EXISTS (
            SELECT 1 FROM public.workers
            WHERE device_id = v_device AND id <> v_worker_id
        ) THEN
            RETURN FALSE;
        END IF;
        IF EXISTS (
            SELECT 1 FROM public.workers
            WHERE id = v_worker_id
              AND is_device_linked IS TRUE
              AND device_id IS NOT NULL
              AND device_id <> v_device
        ) THEN
            RETURN FALSE;
        END IF;

        -- ── كتابات ذرّية (داخل نفس المعاملة) ──
        -- ملاحظة: جدول workers لا يحتوي عمود updated_at في المشروع
        -- الحالي، لذا لا يُكتب هنا (إضافته كانت ستفشل وقت التنفيذ).
        UPDATE public.workers
        SET device_id = v_device,
            is_device_linked = TRUE
        WHERE id = v_worker_id
          AND factory_id = v_req_factory;

        INSERT INTO public.profiles (id, email, factory_id, role, status)
        VALUES (v_uid, v_req_email, v_req_factory, 'employee', 'active')
        ON CONFLICT (id) DO UPDATE
        SET email      = EXCLUDED.email,
            factory_id = EXCLUDED.factory_id;
        -- لا يُحدّث role أوstatus عند التعارض: يحتفظ بالأدوار الموجودة
        -- ويمنع إعادة تفعيل حسابات معطلة أو خفض دور مسؤول إلى employee

        -- استهلاك الطلب: ربطه بـ uid والجهاز نهائيًا
        v_payload := jsonb_set(v_payload, '{consumed_uid}',    to_jsonb(v_uid::text));
        v_payload := jsonb_set(v_payload, '{consumed_device}', to_jsonb(v_device));
        v_payload := jsonb_set(v_payload, '{consumed_at}',     to_jsonb(NOW()::text));
        UPDATE public.pairing_codes
        SET factory_id = v_payload::text
        WHERE code = p_code;

        RETURN TRUE;
    EXCEPTION WHEN OTHERS THEN
        RAISE;
    END;
END;
$$;

GRANT EXECUTE ON FUNCTION public.link_approved_worker_device(TEXT, TEXT, TEXT, TEXT)
TO anon, authenticated;

COMMENT ON FUNCTION public.link_approved_worker_device(TEXT, TEXT, TEXT, TEXT) IS '
ربط جهاز عامل معتمد: يتطلب جلسة Auth (مجهولة أو ببريد العامل)،
يتحقق من طلب الانضمام المعتمد (مصنع/بريد/جهاز من الحمولة)،
يربط workers وينشئ/يحدّث profiles بدور employee فقط،
ويستهلك الطلب مرة واحدة (consumed_uid/consumed_device).
تُرجع TRUE عند النجاح، FALSE عند أي تحقق فاشل (دون أي كتابات).
';

-- --------------------------------------------------------------
-- 2) اعتماد/رفض طلب الانضمام — من الخادم وبصلاحية المدير فقط
-- --------------------------------------------------------------
DROP FUNCTION IF EXISTS public.decide_join_request(TEXT, TEXT);

CREATE FUNCTION public.decide_join_request(p_code TEXT, p_status TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_uid              UUID := auth.uid();
    v_email            TEXT := lower(COALESCE(auth.jwt()->>'email', ''));
    v_payload          JSONB;
    v_status           TEXT;
    v_factory          TEXT;
    v_profile_factory  TEXT;
    v_role             TEXT;
    v_profile_status   TEXT;
BEGIN
    BEGIN
        IF v_uid IS NULL THEN
            RETURN FALSE;
        END IF;
        IF p_status NOT IN ('approved', 'rejected') THEN
            RETURN FALSE;
        END IF;

        SELECT factory_id::jsonb INTO v_payload
        FROM public.pairing_codes
        WHERE code = p_code
        FOR UPDATE;

        IF v_payload IS NULL OR v_payload->>'t' IS DISTINCT FROM 'join_request' THEN
            RETURN FALSE;
        END IF;

        v_status  := v_payload->>'status';
        v_factory := v_payload->>'factory';

        SELECT factory_id, role, status INTO v_profile_factory, v_role, v_profile_status
        FROM public.profiles
        WHERE id = v_uid;

        -- يجب أن يكون للحساب بروفايل نشط (تأكيد هوية الحساب وصلاحيته)
        IF v_profile_factory IS NULL OR v_profile_status IS DISTINCT FROM 'active' THEN
            RETURN FALSE;
        END IF;

        -- التحقق من الصلاحية قبل أي إعادة قرار (idempotent retry)
        -- Super Admin: البريد مطابق + دور admin + بروفايل نشط
        -- مدير/موظف HR: بروفايل لنفس المصنع + دور admin/hr + بروفايل نشط
        IF NOT (
            (v_email = 'mohamedabdo9999933@gmail.com' AND v_role = 'admin')
            OR (v_profile_factory = v_factory AND v_role IN ('admin', 'hr'))
        ) THEN
            RETURN FALSE;
        END IF;

        -- قرار سابق مطابق = إعادة محاولة آمنة؛ قرار نهائي مختلف = مرفوض
        IF v_status = p_status THEN
            RETURN TRUE;
        END IF;
        IF v_status IS DISTINCT FROM 'pending' THEN
            RETURN FALSE;
        END IF;

        v_payload := jsonb_set(v_payload, '{status}',     to_jsonb(p_status));
        v_payload := jsonb_set(v_payload, '{decided_at}', to_jsonb(NOW()::text));
        UPDATE public.pairing_codes
        SET factory_id = v_payload::text,
            is_used    = TRUE
        WHERE code = p_code;

        RETURN TRUE;
    EXCEPTION WHEN OTHERS THEN
        RAISE;
    END;
END;
$$;

GRANT EXECUTE ON FUNCTION public.decide_join_request(TEXT, TEXT)
TO authenticated;

COMMENT ON FUNCTION public.decide_join_request(TEXT, TEXT) IS '
اعتماد/رفض طلب انضمام من الخادم. يتطلب بروفايل admin/hr
لنفس مصنع الطلب (أو بريد Super Admin). القرار النهائي
لا يتغير؛ إعادة نفس القرار تُرجع TRUE.
';
