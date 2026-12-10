-- Order disputes: three refusals reworded (requested change). Same
-- signatures and grants; only the sentences change:
--   "That file has not finished uploading." (a full stop);
--   "Use PDF, JPG, PNG, WebP, MP4 or MOV files, up to 20 MB each." (an empty
--   file gets the same sentence);
--   a response over 4,000 characters: "Keep your response under 4,000 characters."

CREATE OR REPLACE FUNCTION public.dispute_attach(ev order_dispute_events, acting_org uuid, document_ids uuid[])
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  doc public.documents;
  d uuid;
  n int := 0;
  o_id uuid;
  real_type text;
  real_size bigint;
begin
  select order_id into o_id from public.order_disputes where id = ev.dispute_id;
  foreach d in array coalesce(document_ids, '{}') loop
    n := n + 1;
    if n > 8 then
      raise exception 'Add up to 8 supporting files.' using errcode = '22023', hint = 'dispute_files';
    end if;
    select * into doc from public.documents where id = d for update;
    if not found then
      raise exception 'one of those files does not exist' using errcode = 'P0002';
    end if;
    if doc.org_id <> acting_org then
      raise exception 'you can only attach your own files' using errcode = '42501';
    end if;
    if doc.kind <> 'milestone_update' or doc.bucket <> 'org-private'
       or split_part(doc.storage_path, '/', 3) <> o_id::text then
      raise exception 'that file was not uploaded as evidence for this order' using errcode = '22023';
    end if;
    -- Her list: PDF, JPG, PNG, WebP, MP4, MOV, 20 MB each. Read from what
    -- storage itself recorded for the upload, never the documents row alone
    -- (its type and size are the browser's words).
    select coalesce(s.metadata ->> 'mimetype', ''), coalesce((s.metadata ->> 'size')::bigint, 0)
      into real_type, real_size
      from storage.objects s where s.bucket_id = doc.bucket and s.name = doc.storage_path;
    if not found then
      raise exception 'That file has not finished uploading.' using errcode = '22023', hint = 'dispute_files';
    end if;
    if real_type not in ('application/pdf', 'image/jpeg', 'image/png', 'image/webp', 'video/mp4', 'video/quicktime')
       or coalesce(doc.mime_type, '') <> real_type
       or real_size <= 0 or real_size > 20 * 1024 * 1024 then
      raise exception 'Use PDF, JPG, PNG, WebP, MP4 or MOV files, up to 20 MB each.'
        using errcode = '22023', hint = 'dispute_files';
    end if;
    if doc.milestone_update_id is not null or doc.dispute_event_id is not null
       or doc.message_id is not null then
      raise exception 'that file is already attached' using errcode = '22023';
    end if;
    perform set_config('tsc.dispute_link', 'on', true);
    update public.documents set dispute_event_id = ev.id where id = d;
    perform set_config('tsc.dispute_link', 'off', true);
  end loop;
end;
$function$;

CREATE OR REPLACE FUNCTION public.respond_to_order_dispute(target_dispute uuid, acting_org uuid, body text, document_ids uuid[] DEFAULT '{}'::uuid[])
 RETURNS order_disputes
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  d public.order_disputes;
  o public.production_orders;
  ev public.order_dispute_events;
  side text;
  other_org uuid;
  who text;
begin
  select * into d from public.order_disputes where id = target_dispute for update;
  if not found or not public.is_order_party(d.order_id) then
    raise exception 'only the brand or the factory on this order can do this'
      using errcode = '42501', hint = 'dispute_not_party';
  end if;
  select * into o from public.production_orders where id = d.order_id;
  side := public.dispute_side(o, acting_org);
  other_org := case when side = 'brand' then o.factory_org_id else o.brand_org_id end;
  if d.status = 'resolved' then
    raise exception 'This case is resolved.' using errcode = '22023', hint = 'dispute_state';
  end if;
  if char_length(btrim(coalesce(body, ''))) = 0 then
    raise exception 'Write your response.' using errcode = '22023', hint = 'dispute_short';
  end if;
  if char_length(btrim(body)) > 4000 then
    raise exception 'Keep your response under 4,000 characters.' using errcode = '22023', hint = 'dispute_details';
  end if;

  insert into public.order_dispute_events (dispute_id, kind, actor_org_id, actor_user_id, body)
  values (d.id, 'response', acting_org, auth.uid(), btrim(body))
  returning * into ev;
  perform public.dispute_attach(ev, acting_org, document_ids);

  -- Only the side that answers leaves the pending list.
  d.pending_org_ids := array_remove(d.pending_org_ids, acting_org);
  update public.order_disputes
     set pending_org_ids = d.pending_org_ids,
         response_due_on = case when cardinality(d.pending_org_ids) > 0 then d.response_due_on end,
         status = public.dispute_settled_status(d),
         updated_at = now()
   where id = d.id
  returning * into d;

  select name into who from public.orgs where id = acting_org;
  perform public.dispute_notify(other_org, 'dispute_response', d,
    format('%s replied on %s', who, o.order_number), null);
  return d;
end;
$function$;
