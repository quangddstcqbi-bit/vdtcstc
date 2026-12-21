begin;
-- Các đơn vị, công trình và số tiền dưới đây là dữ liệu giả lập.
insert into public.vdtc_units (code, name, level) values
  ('MAU-TINH', 'Ban quản lý dự án mẫu', 'Cấp tỉnh'),
  ('MAU-XA', 'Phường mẫu', 'Cấp xã')
on conflict (code) do nothing;

insert into public.vdtc_allocations
  (budget_year, tracking_code, project_code, title, source, kind, unit_code, planned, assigned, decision)
values
  (2027, 'MAU-01', 'CT-MAU-01', 'Cải tạo tuyến đường mẫu', 'Ngân sách tập trung', 'Dự án', 'MAU-TINH', 8000, 5000, 'Quyết định giả lập 01'),
  (2027, 'MAU-02', 'CT-MAU-02', 'Cải tạo thoát nước khu dân cư mẫu', 'Thu tiền sử dụng đất', 'Dự án', 'MAU-XA', 4500, 3000, 'Quyết định giả lập 02')
on conflict (budget_year, tracking_code) do nothing;
commit;
