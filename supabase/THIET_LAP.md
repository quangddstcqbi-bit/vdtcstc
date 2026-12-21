# Thiết lập giải ngân trực tuyến năm 2027

## Cơ sở dữ liệu thử nghiệm

1. Chạy [001_vdtc.sql](001_vdtc.sql) một lần trong SQL Editor của dự án Supabase. Tập lệnh tạo bảng và phân quyền trong một giao dịch.
2. Chạy [002_du_lieu_thu.sql](002_du_lieu_thu.sql) để tạo hai đơn vị và công trình giả lập.
3. Trong **Authentication**, tắt đăng ký công khai và tạo các tài khoản thử đã được đồng ý. Lấy ID của các tài khoản trong **Users**. Thay ba giá trị ví dụ bằng các UUID đã xác minh trước khi chạy đoạn SQL sau.

```sql
insert into vdtc_private.memberships (user_id, role, unit_code)
values
  ('UUID_TAI_KHOAN_CAP_TINH', 'unit', 'MAU-TINH'),
  ('UUID_TAI_KHOAN_CAP_XA', 'unit', 'MAU-XA'),
  ('UUID_TAI_KHOAN_SO_TAI_CHINH', 'stc', null);
```

## Kết nối Dashboard

Điền khóa `sb_publishable_…` tại hằng số `publishableKey` trong trang [giai-ngan-truc-tuyen.html](../giai-ngan-truc-tuyen.html). Với trang này, mật khẩu đi qua HTTPS đến dịch vụ xác thực của dự án. Phiên đăng nhập được giữ trong bộ nhớ của tab. Khi trang tải lại, người dùng đăng nhập lại.

## Kiểm tra với ba tài khoản

- Tài khoản của mỗi đơn vị nhìn thấy công trình thuộc đơn vị mình. Tài khoản Sở Tài chính xem số liệu cả hai đơn vị.
- Ghi số giải ngân tháng 1 và tháng 2 từ tài khoản đơn vị. Nhập 0 để xác nhận không phát sinh. Đối chiếu kết quả tổng hợp bằng tài khoản Sở Tài chính.
- Mở cùng một dòng ở hai tab rồi lưu từ tab thứ nhất. Tab thứ hai phải yêu cầu tải lại nếu lưu bản cũ.
- Kiểm tra việc từ chối đọc khi chưa đăng nhập và từ chối ghi khi dùng tài khoản Sở Tài chính.

File Excel đối chiếu và dữ liệu giải ngân thật được nhập vào môi trường đã được cơ quan chấp thuận.
