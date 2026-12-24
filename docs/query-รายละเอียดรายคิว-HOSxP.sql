-- ============================================================================
--  Dashboard ระยะเวลารอคอย -> ตาราง "รายละเอียดรายคิว"  (PostgreSQL / HOSxP)
--  ห้องนี้ = จ่ายยา OPD (sys_id 25) , ห้องคู่ = ห้องการเงิน (sys_id 30)
--  เปลี่ยนวันที่ / sys_id ได้ที่ CTE "p" ด้านล่างจุดเดียว
-- ============================================================================
--  คอลัมน์บนหน้าจอ -> ที่มา
--   ออกคิว (คิว)              app_queue_opd.issued_at
--   บันทึกใบสั่งยา (HOSxP)    MIN(rx_dispenser_detail.rx_dispenser_datetime) type 1
--   จัดยา (HOSxP)             ... type 2
--   ตรวจยา (HOSxP)            ... type 3
--   จ่ายยา (HOSxP)            ... type 4
--   เรียกครั้งแรก (คิว)       MIN(app_queue_events.event_at) 'called' ของห้องนี้
--   การเงิน รับคิว (คิว)      MIN(event_at) 'issued' ของห้องการเงิน (VN เดียวกัน)
--   การเงิน เรียก (คิว)       MIN(event_at) 'called' ของห้องการเงิน
--   เรียกจ่ายยา (คิว ล่าสุด)  app_queue_opd.called_at
--   รอตรวจ                    ตรวจยา - บันทึกใบสั่งยา   (นาที)
--   รอจ่าย                    จ่ายยา - ตรวจยา          (นาที)
--   รวม นาที (ออกคิว->เรียก)   เรียกจ่ายยา - ออกคิว      (นาที)
--   รวม นาที (ออกคิว->จ่ายยา)  จ่ายยา HOSxP - ออกคิว     (นาที)
--   สถานะ                     app_queue_opd.status (waiting=รอ , called=เรียกแล้ว , noshow=ไม่มา)
--
--  หมายเหตุ: คิวของ "วันนี้" ในหน้าจอ ใช้เวลาเรียกล่าสุดจากบันทึกการเรียกในโปรแกรมแทน called_at
--  ถ้า called_at ในตารางยังไม่อัปเดต ตัวเลข "เรียกจ่ายยา / รวม (ออกคิว->เรียก)" ของวันนี้อาจต่างจากหน้าจอเล็กน้อย
--  ช่องที่ติดลบ (เช่นจ่ายยาก่อนออกคิว) หน้าจอแสดง "-" -> ที่นี่ให้เป็น NULL เหมือนกัน
-- ============================================================================

WITH p AS (
  SELECT 25 AS sys_id,              -- ห้องนี้ (จ่ายยา OPD)
         30 AS other_sys_id,        -- ห้องคู่ (ห้องการเงิน)
         CURRENT_DATE AS d_from,    -- ตัวอย่างช่วงวันที่: DATE '2026-12-01'
         CURRENT_DATE AS d_to       --                    DATE '2026-12-22'
),
-- 1. คิวที่ออกในช่วงวันที่ (ประวัติคิวของระบบ)
q AS (
  SELECT o.id, o.service_date, o.vn, o.type_id, o.type_name, o.prefix, o.display,
         o.hn, o.qn, o.patient_name, o.status, o.issued_at, o.called_at
    FROM app_queue_opd o, p
   WHERE o.sys_id = p.sys_id
     AND o.service_date BETWEEN p.d_from AND p.d_to
),
-- 2. เวลาแต่ละขั้นตอนห้องยาจาก HOSxP (ครั้งแรกของ VN) + ชื่อผู้ทำ
rx AS (
  SELECT r.vn,
         MIN(CASE WHEN r.rx_dispenser_type_id = 1 THEN r.rx_dispenser_datetime END) AS t_record,
         MIN(CASE WHEN r.rx_dispenser_type_id = 2 THEN r.rx_dispenser_datetime END) AS t_prepare,
         MIN(CASE WHEN r.rx_dispenser_type_id = 3 THEN r.rx_dispenser_datetime END) AS t_check,
         MIN(CASE WHEN r.rx_dispenser_type_id = 4 THEN r.rx_dispenser_datetime END) AS t_dispense,
         MAX(CASE WHEN r.rx_dispenser_type_id = 1 THEN COALESCE(f.officer_name, r.staff) END) AS by_record,
         MAX(CASE WHEN r.rx_dispenser_type_id = 2 THEN COALESCE(f.officer_name, r.staff) END) AS by_prepare,
         MAX(CASE WHEN r.rx_dispenser_type_id = 3 THEN COALESCE(f.officer_name, r.staff) END) AS by_check,
         MAX(CASE WHEN r.rx_dispenser_type_id = 4 THEN COALESCE(f.officer_name, r.staff) END) AS by_dispense
    FROM rx_dispenser_detail r
    LEFT JOIN officer f ON f.officer_login_name = r.staff
   WHERE r.rx_dispenser_type_id IN (1, 2, 3, 4)
     AND r.vn IN (SELECT vn FROM q WHERE vn IS NOT NULL)
   GROUP BY r.vn
),
-- 3. เวลาเรียกแยกห้อง: ห้องนี้ / ห้องการเงิน (app_queue_events - e.sys_id = ห้องที่เกิดเหตุการณ์)
ev AS (
  SELECT o.vn,
         MIN(CASE WHEN e.sys_id = p.sys_id       AND e.event_type = 'called' THEN e.event_at END) AS t_call1,
         MIN(CASE WHEN e.sys_id = p.other_sys_id AND e.event_type = 'issued' THEN e.event_at END) AS t_other_in,
         MIN(CASE WHEN e.sys_id = p.other_sys_id AND e.event_type = 'called' THEN e.event_at END) AS t_other_call
    FROM app_queue_opd o
    JOIN app_queue_events e ON e.ticket_id = o.id
    CROSS JOIN p
   WHERE o.service_date BETWEEN p.d_from AND p.d_to
     AND e.event_type IN ('issued', 'called')
     AND o.vn IN (SELECT vn FROM q WHERE vn IS NOT NULL)
   GROUP BY o.vn
),
-- 4. ประกอบแถว
t AS (
  SELECT q.*, rx.t_record, rx.t_prepare, rx.t_check, rx.t_dispense,
         rx.by_record, rx.by_prepare, rx.by_check, rx.by_dispense,
         COALESCE(ev.t_call1, q.called_at) AS t_call1, ev.t_other_in, ev.t_other_call,
         v.pttype, pt.name AS pttype_name
    FROM q
    LEFT JOIN rx     ON rx.vn = q.vn
    LEFT JOIN ev     ON ev.vn = q.vn
    LEFT JOIN ovst v ON v.vn  = q.vn
    LEFT JOIN pttype pt ON pt.pttype = v.pttype
)
SELECT t.service_date                                   AS "วันที่",
       t.display                                        AS "เลขคิว",
       t.type_name                                      AS "ประเภท",
       t.hn                                             AS "HN",
       t.qn                                             AS "QN",
       t.patient_name                                   AS "ชื่อผู้รับบริการ",
       t.pttype || ' ' || COALESCE(t.pttype_name, '')   AS "สิทธิ",
       to_char(t.issued_at,    'HH24:MI:SS')            AS "ออกคิว (คิว)",
       to_char(t.t_record,     'HH24:MI:SS')            AS "บันทึกใบสั่งยา (HOSxP)",
       to_char(t.t_prepare,    'HH24:MI:SS')            AS "จัดยา (HOSxP)",
       to_char(t.t_check,      'HH24:MI:SS')            AS "ตรวจยา (HOSxP)",
       to_char(t.t_dispense,   'HH24:MI:SS')            AS "จ่ายยา (HOSxP)",
       to_char(t.t_call1,      'HH24:MI:SS')            AS "เรียกครั้งแรก (คิว)",
       to_char(t.t_other_in,   'HH24:MI:SS')            AS "การเงิน รับคิว (คิว)",
       to_char(t.t_other_call, 'HH24:MI:SS')            AS "การเงิน เรียก (คิว)",
       to_char(t.called_at,    'HH24:MI:SS')            AS "เรียกจ่ายยา (คิว ล่าสุด)",
       CASE WHEN t.t_check    >= t.t_record  THEN ROUND(EXTRACT(EPOCH FROM t.t_check    - t.t_record)  / 60.0, 2) END AS "รอตรวจ นาที (บันทึก->ตรวจ)",
       CASE WHEN t.t_dispense >= t.t_check   THEN ROUND(EXTRACT(EPOCH FROM t.t_dispense - t.t_check)   / 60.0, 2) END AS "รอจ่าย นาที (ตรวจ->จ่าย)",
       CASE WHEN t.called_at  >= t.issued_at THEN ROUND(EXTRACT(EPOCH FROM t.called_at  - t.issued_at) / 60.0, 2) END AS "รวม นาที (ออกคิว->เรียก)",
       CASE WHEN t.t_dispense >= t.issued_at THEN ROUND(EXTRACT(EPOCH FROM t.t_dispense - t.issued_at) / 60.0, 2) END AS "รวม นาที (ออกคิว->จ่ายยา HOSxP)",
       CASE t.status WHEN 'waiting' THEN 'รอ' WHEN 'called' THEN 'เรียกแล้ว' WHEN 'noshow' THEN 'ไม่มา' ELSE t.status END AS "สถานะ",
       t.by_record AS "ผู้บันทึก", t.by_prepare AS "ผู้จัดยา", t.by_check AS "ผู้ตรวจ", t.by_dispense AS "ผู้จ่าย"
  FROM t
 ORDER BY t.service_date, t.issued_at;
