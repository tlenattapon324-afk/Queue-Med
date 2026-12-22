-- เคสที่นานที่สุด 10 อันดับ : ออกคิว -> จ่ายยา (HOSxP)      [PostgreSQL, อ่านอย่างเดียว]
-- ออกคิว = app_queue_opd.issued_at (ตารางของระบบคิว)
-- จ่ายยา = rx_dispenser_detail.rx_dispenser_datetime ที่ rx_dispenser_type_id = 4 (ครั้งแรกของ VN)
SELECT q.service_date                                   AS "วันที่",
       q.display                                        AS "เลขคิว",
       q.type_name                                      AS "ประเภท",
       q.hn                                             AS "HN",
       q.patient_name                                   AS "ชื่อผู้รับบริการ",
       p.name                                           AS "สิทธิ",
       date_trunc('second', q.issued_at)                   AS "ออกคิว",
       date_trunc('second', d.dispensed_at)                   AS "จ่ายยา (HOSxP)",
       ROUND((EXTRACT(EPOCH FROM (d.dispensed_at - q.issued_at)) / 60)::numeric, 1) AS "รวม (นาที)"
FROM app_queue_opd q
JOIN (
       SELECT r.vn, MIN(r.rx_dispenser_datetime) AS dispensed_at
       FROM rx_dispenser_detail r
       WHERE r.rx_dispenser_type_id = 4
         AND r.vn IN (SELECT a.vn FROM app_queue_opd a
                      WHERE a.sys_id = 25
                        AND a.service_date BETWEEN CURRENT_DATE AND CURRENT_DATE)   -- (1) ช่วงวันที่
       GROUP BY r.vn
     ) d ON d.vn = q.vn
LEFT JOIN ovst   o ON o.vn = q.vn
LEFT JOIN pttype p ON p.pttype = o.pttype
WHERE q.sys_id = 25                                                                 -- 25 = จ่ายยา OPD
  AND q.service_date BETWEEN CURRENT_DATE AND CURRENT_DATE                          -- (2) ช่วงวันที่ ให้ตรงกับ (1)
  AND d.dispensed_at >= q.issued_at
ORDER BY d.dispensed_at - q.issued_at DESC
LIMIT 10;                                                                           -- ลบบรรทัดนี้ถ้าต้องการทุกคิว
