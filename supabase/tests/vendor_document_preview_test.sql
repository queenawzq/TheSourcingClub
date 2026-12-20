begin;
create extension if not exists pgtap with schema extensions;
select plan(26);
insert into auth.users(id,email) values ('dd000000-0000-0000-0000-000000000001','preview-brand@example.com'),('dd000000-0000-0000-0000-000000000004','preview-unapproved-brand@example.com'),('dd000000-0000-0000-0000-000000000002','preview-outsider@example.com'),('dd000000-0000-0000-0000-000000000003','preview-other-vendor@example.com');
insert into public.orgs(id,type,name,slug) values ('dd000000-0000-0000-0000-000000000010','brand','Preview Brand','pgtap-preview-brand'),('dd000000-0000-0000-0000-000000000011','brand','Unapproved Brand','pgtap-preview-unapproved-brand'),('dd000000-0000-0000-0000-000000000020','factory','Preview Factory','pgtap-preview-factory'),('dd000000-0000-0000-0000-000000000021','factory','Other Vendor','pgtap-preview-other-vendor');
-- TSC approved the first brand; the second is waiting for review.
insert into public.brand_profiles(org_id,verification_status) values ('dd000000-0000-0000-0000-000000000010','verified'),('dd000000-0000-0000-0000-000000000011','pending');
insert into public.org_members(org_id,user_id,role) values ('dd000000-0000-0000-0000-000000000010','dd000000-0000-0000-0000-000000000001','owner'),('dd000000-0000-0000-0000-000000000011','dd000000-0000-0000-0000-000000000004','owner'),('dd000000-0000-0000-0000-000000000021','dd000000-0000-0000-0000-000000000003','owner');
insert into storage.objects(bucket_id,name) values ('org-private','dd000000-0000-0000-0000-000000000020/license.pdf'),('org-private','dd000000-0000-0000-0000-000000000020/certificate.pdf'),('org-private','dd000000-0000-0000-0000-000000000020/old-license.pdf'),('org-private','dd000000-0000-0000-0000-000000000020/rejected.pdf');
insert into public.factory_profiles(org_id,published_at) values ('dd000000-0000-0000-0000-000000000020',now());
insert into public.documents(id,org_id,kind,bucket,storage_path,file_name) values
('dd000000-0000-0000-0000-000000000030','dd000000-0000-0000-0000-000000000020','business_registration','org-private','dd000000-0000-0000-0000-000000000020/license.pdf','license.pdf'),
('dd000000-0000-0000-0000-000000000031','dd000000-0000-0000-0000-000000000020','certificate','org-private','dd000000-0000-0000-0000-000000000020/certificate.pdf','certificate.pdf'),
('dd000000-0000-0000-0000-000000000032','dd000000-0000-0000-0000-000000000020','contract','org-private','dd000000-0000-0000-0000-000000000020/contract.pdf','contract.pdf');
-- A registration the vendor has since replaced, and a certificate staff rejected.
insert into public.documents(id,org_id,kind,bucket,storage_path,file_name,created_at) values
('dd000000-0000-0000-0000-000000000033','dd000000-0000-0000-0000-000000000020','business_registration','org-private','dd000000-0000-0000-0000-000000000020/old-license.pdf','old-license.pdf',now() - interval '1 year');
insert into public.documents(id,org_id,kind,bucket,storage_path,file_name,status) values
('dd000000-0000-0000-0000-000000000034','dd000000-0000-0000-0000-000000000020','certificate','org-private','dd000000-0000-0000-0000-000000000020/rejected.pdf','rejected.pdf','rejected');
set local role authenticated;
set local request.jwt.claims = '{"sub":"dd000000-0000-0000-0000-000000000001","role":"authenticated"}';
-- An approved brand opens a published vendor's registration and certificates (20261220100000).
select ok(public.can_preview_vendor_document('dd000000-0000-0000-0000-000000000030'),'An approved brand can open a published vendor''s registration document');
select is((select count(*)::int from public.documents where id = 'dd000000-0000-0000-0000-000000000030'), 1, 'and read its row');
select is((select count(*)::int from storage.objects where bucket_id = 'org-private' and name = 'dd000000-0000-0000-0000-000000000020/license.pdf'), 1, 'and its file');
select ok(public.can_preview_vendor_document('dd000000-0000-0000-0000-000000000031'),'Brand can preview unverified certificate');
select is((select count(*)::int from storage.objects where bucket_id = 'org-private' and name = 'dd000000-0000-0000-0000-000000000020/certificate.pdf'), 1, 'and the certificate''s file');
select ok(not public.can_preview_vendor_document('dd000000-0000-0000-0000-000000000032'),'Contracts stay private');
-- Only what the vendor's own page shows: the current registration, no rejected file.
select ok(not public.can_preview_vendor_document('dd000000-0000-0000-0000-000000000033'),'A brand cannot open a registration the vendor replaced');
select is((select count(*)::int from storage.objects where bucket_id = 'org-private' and name = 'dd000000-0000-0000-0000-000000000020/old-license.pdf'), 0, 'nor its file');
select ok(not public.can_preview_vendor_document('dd000000-0000-0000-0000-000000000034'),'nor a certificate staff rejected');
select is((select count(*)::int from storage.objects where bucket_id = 'org-private' and name = 'dd000000-0000-0000-0000-000000000020/rejected.pdf'), 0, 'nor its file');
select is((select array_agg(id::text order by id) from public.documents where org_id = 'dd000000-0000-0000-0000-000000000020'), array['dd000000-0000-0000-0000-000000000030','dd000000-0000-0000-0000-000000000031'], 'its rows are the current registration and the certificate');
-- A brand TSC has not approved: certificates yes, the registration no.
set local request.jwt.claims = '{"sub":"dd000000-0000-0000-0000-000000000004","role":"authenticated"}';
select ok(not public.can_preview_vendor_document('dd000000-0000-0000-0000-000000000030'),'A brand not yet approved cannot open the registration');
select is((select count(*)::int from public.documents where id = 'dd000000-0000-0000-0000-000000000030'), 0, 'nor read its row');
select is((select count(*)::int from storage.objects where bucket_id = 'org-private' and name = 'dd000000-0000-0000-0000-000000000020/license.pdf'), 0, 'nor its file, so no signed link');
select ok(public.can_preview_vendor_document('dd000000-0000-0000-0000-000000000031'),'but opens a certificate');
select is((select count(*)::int from storage.objects where bucket_id = 'org-private' and name = 'dd000000-0000-0000-0000-000000000020/certificate.pdf'), 1, 'and its file');
-- Someone in no company.
set local request.jwt.claims = '{"sub":"dd000000-0000-0000-0000-000000000002","role":"authenticated"}';
select ok(not public.can_preview_vendor_document('dd000000-0000-0000-0000-000000000030'),'Nonbrand cannot preview');
select is((select count(*)::int from storage.objects where bucket_id = 'org-private' and name like 'dd000000-0000-0000-0000-000000000020/%'), 0, 'nor read either file');
-- Another vendor.
set local request.jwt.claims = '{"sub":"dd000000-0000-0000-0000-000000000003","role":"authenticated"}';
select ok(not public.can_preview_vendor_document('dd000000-0000-0000-0000-000000000030'),'Another vendor cannot open the registration');
select ok(not public.can_preview_vendor_document('dd000000-0000-0000-0000-000000000031'),'nor the certificate');
select is((select count(*)::int from public.documents where org_id = 'dd000000-0000-0000-0000-000000000020'), 0, 'nor read their rows');
-- A signed-out visitor.
reset role;
set local role anon;
select throws_ok($$select public.can_preview_vendor_document('dd000000-0000-0000-0000-000000000030')$$, '42501', null, 'A signed-out visitor cannot call it');
select is((select count(*)::int from storage.objects where bucket_id = 'org-private' and name like 'dd000000-0000-0000-0000-000000000020/%'), 0, 'nor read either file');
reset role;
update public.factory_profiles set published_at = null where org_id = 'dd000000-0000-0000-0000-000000000020';
set local role authenticated;
set local request.jwt.claims = '{"sub":"dd000000-0000-0000-0000-000000000001","role":"authenticated"}';
select ok(not public.can_preview_vendor_document('dd000000-0000-0000-0000-000000000030'),'Unpublished vendor documents stay private');
select ok(not public.can_preview_vendor_document('dd000000-0000-0000-0000-000000000031'),'certificates too');
select is((select count(*)::int from storage.objects where bucket_id = 'org-private' and name like 'dd000000-0000-0000-0000-000000000020/%'), 0, 'and their files');
select * from finish();
rollback;
