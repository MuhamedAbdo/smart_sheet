CREATE TABLE IF NOT EXISTS public.customer_image_cancellations (
  factory_id text NOT NULL,
  customer_sync_id text NOT NULL,
  cloudinary_public_id text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT customer_image_cancellations_pkey
    PRIMARY KEY (factory_id, customer_sync_id, cloudinary_public_id),
  CONSTRAINT customer_image_cancellations_public_id_format
    CHECK (
      cloudinary_public_id ~
      '^assets/folders/home/smart_sheet/[^/]+/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    )
);

REVOKE ALL ON TABLE public.customer_image_cancellations
  FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.append_customer_image_url(
  p_sync_id text,
  p_image_url text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_factory_id text;
  v_image_paths text[];
  v_url_path text;
  v_expected_folder text;
  v_public_id text;
  v_cloudinary_public_id text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;
  IF p_sync_id IS NULL OR btrim(p_sync_id) = '' THEN
    RAISE EXCEPTION 'Customer sync ID is required';
  END IF;
  IF p_image_url IS NULL OR length(p_image_url) > 2048 THEN
    RAISE EXCEPTION 'A valid Cloudinary URL is required';
  END IF;

  SELECT profile.factory_id
    INTO v_factory_id
    FROM public.profiles AS profile
   WHERE profile.id = auth.uid()
     AND profile.status = 'active';

  IF NOT FOUND OR v_factory_id IS NULL OR btrim(v_factory_id) = '' THEN
    RAISE EXCEPTION 'An active factory profile is required';
  END IF;

  IF p_image_url !~
    '^https://res\.cloudinary\.com/f0yihpiy/image/upload/(v[0-9]+/)?[^?#]+$'
  THEN
    RAISE EXCEPTION 'URL is not a valid Smart Sheet Cloudinary asset';
  END IF;

  v_url_path := regexp_replace(
    p_image_url,
    '^https://res\.cloudinary\.com/f0yihpiy/image/upload/(v[0-9]+/)?',
    ''
  );
  v_expected_folder :=
    'assets/folders/home/smart_sheet/' || v_factory_id || '/';
  IF left(v_url_path, length(v_expected_folder)) <> v_expected_folder THEN
    RAISE EXCEPTION 'URL is outside the authenticated factory asset folder';
  END IF;

  v_public_id := substring(v_url_path FROM length(v_expected_folder) + 1);
  IF v_public_id !~
    '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.webp$'
  THEN
    RAISE EXCEPTION 'URL does not contain a valid Smart Sheet public_id';
  END IF;
  v_public_id := left(v_public_id, length(v_public_id) - 5);
  v_cloudinary_public_id := v_expected_folder || v_public_id;

  SELECT customer.image_paths
    INTO v_image_paths
    FROM public.customers AS customer
   WHERE customer.sync_id = p_sync_id
     AND customer.factory_id = v_factory_id
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Customer does not belong to the authenticated factory';
  END IF;

  IF EXISTS (
    SELECT 1
      FROM public.customer_image_cancellations AS cancellation
     WHERE cancellation.factory_id = v_factory_id
       AND cancellation.customer_sync_id = p_sync_id
       AND cancellation.cloudinary_public_id = v_cloudinary_public_id
  ) THEN
    RAISE EXCEPTION 'Customer image has been cancelled';
  END IF;

  v_image_paths := COALESCE(v_image_paths, ARRAY[]::text[]);
  IF p_image_url = ANY(v_image_paths) THEN
    RETURN false;
  END IF;

  UPDATE public.customers AS customer
     SET image_paths = array_append(v_image_paths, p_image_url)
   WHERE customer.sync_id = p_sync_id
     AND customer.factory_id = v_factory_id;

  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION public.cancel_customer_image_url(
  p_sync_id text,
  p_public_id text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_factory_id text;
  v_image_paths text[];
  v_expected_folder text;
  v_image_url text;
  v_url_path text;
  v_new_image_paths text[] := ARRAY[]::text[];
  v_deleted boolean := false;
  v_changed boolean;
  v_public_id text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;
  IF p_sync_id IS NULL OR btrim(p_sync_id) = '' THEN
    RAISE EXCEPTION 'Customer sync ID is required';
  END IF;
  SELECT profile.factory_id
    INTO v_factory_id
    FROM public.profiles AS profile
   WHERE profile.id = auth.uid()
     AND profile.status = 'active';

  IF NOT FOUND OR v_factory_id IS NULL OR btrim(v_factory_id) = '' THEN
    RAISE EXCEPTION 'An active factory profile is required';
  END IF;

  v_expected_folder :=
    'assets/folders/home/smart_sheet/' || v_factory_id || '/';
  IF p_public_id IS NULL
     OR left(p_public_id, length(v_expected_folder)) <> v_expected_folder
  THEN
    RAISE EXCEPTION 'Cloudinary public_id is outside the authenticated factory folder';
  END IF;
  v_public_id := substring(p_public_id FROM length(v_expected_folder) + 1);
  IF v_public_id !~
    '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  THEN
    RAISE EXCEPTION 'A valid Cloudinary public_id is required';
  END IF;

  SELECT customer.image_paths
    INTO v_image_paths
    FROM public.customers AS customer
   WHERE customer.sync_id = p_sync_id
     AND customer.factory_id = v_factory_id
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Customer does not belong to the authenticated factory';
  END IF;

  INSERT INTO public.customer_image_cancellations (
    factory_id,
    customer_sync_id,
    cloudinary_public_id
  )
  VALUES (v_factory_id, p_sync_id, p_public_id)
  ON CONFLICT (factory_id, customer_sync_id, cloudinary_public_id)
  DO NOTHING;
  v_changed := FOUND;

  FOREACH v_image_url IN ARRAY COALESCE(v_image_paths, ARRAY[]::text[])
  LOOP
    v_url_path := regexp_replace(
      split_part(split_part(v_image_url, '?', 1), '#', 1),
      '^https://res\.cloudinary\.com/f0yihpiy/image/upload/(v[0-9]+/)?',
      ''
    );
    IF v_image_url IS NOT NULL
       AND left(v_url_path, length(v_expected_folder)) = v_expected_folder
       AND substring(v_url_path FROM length(v_expected_folder) + 1) =
         v_public_id || '.webp'
    THEN
      v_deleted := true;
    ELSE
      v_new_image_paths := array_append(v_new_image_paths, v_image_url);
    END IF;
  END LOOP;

  UPDATE public.customers AS customer
     SET image_paths = v_new_image_paths
   WHERE customer.sync_id = p_sync_id
     AND customer.factory_id = v_factory_id
     AND customer.image_paths IS DISTINCT FROM v_new_image_paths;

  RETURN v_changed OR v_deleted;
END;
$function$;

CREATE OR REPLACE FUNCTION public.filter_cancelled_customer_image_urls()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
  v_expected_folder text;
  v_image_url text;
  v_url_path text;
  v_public_id text;
  v_filtered_paths text[] := ARRAY[]::text[];
BEGIN
  IF NEW.factory_id IS NULL OR NEW.sync_id IS NULL THEN
    RETURN NEW;
  END IF;

  v_expected_folder :=
    'assets/folders/home/smart_sheet/' || NEW.factory_id::text || '/';
  FOREACH v_image_url IN ARRAY COALESCE(NEW.image_paths, ARRAY[]::text[])
  LOOP
    v_url_path := regexp_replace(
      split_part(split_part(v_image_url, '?', 1), '#', 1),
      '^https://res\.cloudinary\.com/f0yihpiy/image/upload/(v[0-9]+/)?',
      ''
    );
    IF v_image_url IS NOT NULL
       AND left(v_url_path, length(v_expected_folder)) = v_expected_folder
    THEN
      v_public_id := substring(v_url_path FROM length(v_expected_folder) + 1);
      IF v_public_id ~
        '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.webp$'
         AND EXISTS (
           SELECT 1
             FROM public.customer_image_cancellations AS cancellation
            WHERE cancellation.factory_id = NEW.factory_id::text
              AND cancellation.customer_sync_id = NEW.sync_id::text
              AND cancellation.cloudinary_public_id =
                v_expected_folder || left(v_public_id, length(v_public_id) - 5)
         )
      THEN
        CONTINUE;
      END IF;
    END IF;
    v_filtered_paths := array_append(v_filtered_paths, v_image_url);
  END LOOP;

  NEW.image_paths := v_filtered_paths;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS filter_cancelled_customer_image_urls
  ON public.customers;
CREATE TRIGGER filter_cancelled_customer_image_urls
  BEFORE INSERT OR UPDATE OF image_paths ON public.customers
  FOR EACH ROW
  EXECUTE FUNCTION public.filter_cancelled_customer_image_urls();

REVOKE ALL ON FUNCTION public.append_customer_image_url(text, text)
  FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.cancel_customer_image_url(text, text)
  FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.filter_cancelled_customer_image_urls()
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.append_customer_image_url(text, text)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_customer_image_url(text, text)
  TO authenticated;
