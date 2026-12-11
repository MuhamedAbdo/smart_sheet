-- ==============================================================
-- Fix Database Issues for Smart Sheet
-- Date: 2026-12-11
-- ==============================================================
-- This SQL file fixes the following issues:
-- 1. Creates/verifies the factories table
-- 2. Fixes permissions for worker_department_transfers
-- 3. Ensures proper RLS policies for key tables
-- ==============================================================

-- ==============================================================
-- 1) Create factories table (if not exists)
-- ==============================================================
CREATE TABLE IF NOT EXISTS public.factories (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    factory_id TEXT UNIQUE NOT NULL,
    name TEXT NOT NULL,
    factory_code TEXT,
    email TEXT,
    created_at TIMESTAMPTZ DEFAULT now(),
    updated_at TIMESTAMPTZ DEFAULT now()
);

COMMENT ON TABLE public.factories IS 'جدول المصانع - يخزن معلومات كل مصنع في النظام';
COMMENT ON COLUMN public.factories.factory_id IS 'معرف المصنع الفريد (مثل: FACT-1234)';
COMMENT ON COLUMN public.factories.factory_code IS 'كود المصنع للاستخدام الداخلي';

-- Enable RLS
ALTER TABLE public.factories ENABLE ROW LEVEL SECURITY;

-- Policy: Allow Super Admin to manage factories
DROP POLICY IF EXISTS "factories_super_admin_all" ON public.factories;
CREATE POLICY "factories_super_admin_all"
ON public.factories FOR ALL
USING (
    auth.uid() IN (
        SELECT id FROM public.profiles 
        WHERE role = 'super_admin' OR email = 'mohamedabdo9999933@gmail.com'
    )
);

-- Policy: Allow authenticated users to read factories
DROP POLICY IF EXISTS "factories_authenticated_select" ON public.factories;
CREATE POLICY "factories_authenticated_select"
ON public.factories FOR SELECT
USING (auth.role() = 'authenticated');

-- ==============================================================
-- 2) Fix permissions for worker_department_transfers
-- ==============================================================
-- Grant SELECT permission to anon and authenticated roles
GRANT SELECT ON public.worker_department_transfers TO anon;
GRANT SELECT ON public.worker_department_transfers TO authenticated;
GRANT INSERT ON public.worker_department_transfers TO authenticated;
GRANT UPDATE ON public.worker_department_transfers TO authenticated;
GRANT DELETE ON public.worker_department_transfers TO authenticated;

-- ==============================================================
-- 3) Verify and fix RLS policies for key tables
-- ==============================================================

-- factories table - ensure policies exist
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_policies 
        WHERE tablename = 'factories' 
        AND schemaname = 'public'
    ) THEN
        CREATE POLICY "factories_authenticated_select" 
        ON public.factories FOR SELECT 
        USING (auth.role() = 'authenticated');
    END IF;
END $$;

-- profiles table - ensure proper policies
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_policies 
        WHERE tablename = 'profiles' 
        AND schemaname = 'public'
        AND policyname = 'profiles_authenticated_select'
    ) THEN
        CREATE POLICY "profiles_authenticated_select"
        ON public.profiles FOR SELECT
        USING (auth.role() = 'authenticated');
    END IF;
END $$;

-- ==============================================================
-- 4) Create sample factories (for testing)
-- Uncomment the lines below to create sample factories
-- ==============================================================
/*
INSERT INTO public.factories (factory_id, name, factory_code, email)
VALUES 
    ('FACT-1001', 'cartpress', 'CP001', 'admin@cartpress.com'),
    ('FACT-1002', 'مصنع تجريبي', 'TEST001', 'admin@test-factory.com')
ON CONFLICT (factory_id) DO NOTHING;
*/

-- ==============================================================
-- 5) Verification queries (run these to check the results)
-- ==============================================================
-- SELECT * FROM public.factories;
-- SELECT policyname, tablename FROM pg_policies WHERE tablename IN ('factories', 'worker_department_transfers', 'profiles');
-- SELECT tablename, grantee, privilege FROM information_schema.role_table_grants WHERE tablename = 'worker_department_transfers';
