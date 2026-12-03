-- Healthcare Analytics for Patient Outcomes & Hospital Performance
USE Healthcare;
GO
-- The four helper tables below are created only when they don't already exist.
/*========================================================================
  1. **Normalizaion** (MULTI-VALUE ATTRIBUTES: DIMENSIONS + BRIDGE TABLES)
========================================================================*/
IF OBJECT_ID('dbo.Dim_Comorbidities', 'U') IS NULL
    CREATE TABLE dbo.Dim_Comorbidities
    (
        comorbidity_id   INT IDENTITY(1,1) NOT NULL,
        comorbidity_name NVARCHAR(100) NOT NULL,
        CONSTRAINT PK_Dim_Comorbidities PRIMARY KEY (comorbidity_id),
        CONSTRAINT UQ_Dim_Comorbidities_Name UNIQUE (comorbidity_name)
    );

IF OBJECT_ID('dbo.Encounter_Comorbidities_Bridge', 'U') IS NULL
    CREATE TABLE dbo.Encounter_Comorbidities_Bridge
    (
        encounter_id   NVARCHAR(50) NOT NULL,
        comorbidity_id INT NOT NULL,
        CONSTRAINT PK_Encounter_Comorbidities_Bridge
            PRIMARY KEY (encounter_id, comorbidity_id)
    );

IF OBJECT_ID('dbo.Dim_Contributing_Factors', 'U') IS NULL
    CREATE TABLE dbo.Dim_Contributing_Factors
    (
        factor_id   INT IDENTITY(1,1) NOT NULL,
        factor_name NVARCHAR(150) NOT NULL,
        CONSTRAINT PK_Dim_Contributing_Factors PRIMARY KEY (factor_id),
        CONSTRAINT UQ_Dim_Contributing_Factors_Name UNIQUE (factor_name)
    );

IF OBJECT_ID('dbo.Death_Contributing_Factors_Bridge', 'U') IS NULL
    CREATE TABLE dbo.Death_Contributing_Factors_Bridge
    (
        death_record_key NVARCHAR(50) NOT NULL,
        factor_id        INT NOT NULL,
        CONSTRAINT PK_Death_Contributing_Factors_Bridge
            PRIMARY KEY (death_record_key, factor_id)
    );
GO

-- Remove leftover 'none' placeholder rows from helper dimensions and bridges, not Fact tables.
DELETE b
FROM dbo.Encounter_Comorbidities_Bridge b
JOIN dbo.Dim_Comorbidities c
    ON c.comorbidity_id = b.comorbidity_id
WHERE LOWER(LTRIM(RTRIM(c.comorbidity_name))) = 'none';

DELETE c
FROM dbo.Dim_Comorbidities c
WHERE LOWER(LTRIM(RTRIM(c.comorbidity_name))) = 'none'
  AND NOT EXISTS
  (
      SELECT 1
      FROM dbo.Encounter_Comorbidities_Bridge b
      WHERE b.comorbidity_id = c.comorbidity_id
  );
DELETE b
FROM dbo.Death_Contributing_Factors_Bridge b
JOIN dbo.Dim_Contributing_Factors f
    ON f.factor_id = b.factor_id
WHERE LOWER(LTRIM(RTRIM(f.factor_name))) = 'none';

DELETE f
FROM dbo.Dim_Contributing_Factors f
WHERE LOWER(LTRIM(RTRIM(f.factor_name))) = 'none'
  AND NOT EXISTS
  (
      SELECT 1
      FROM dbo.Death_Contributing_Factors_Bridge b
      WHERE b.factor_id = f.factor_id
  );
GO

-- Fill Comorbidities dimension (exclude blanks and the placeholder None).
INSERT INTO dbo.Dim_Comorbidities (comorbidity_name)
SELECT DISTINCT LTRIM(RTRIM(s.value))
FROM dbo.Fact_Encounters e
CROSS APPLY STRING_SPLIT(e.comorbidities, ',') s
WHERE e.comorbidities IS NOT NULL
  AND LTRIM(RTRIM(s.value)) <> ''
  AND LOWER(LTRIM(RTRIM(s.value))) <> 'none'
  AND NOT EXISTS
  (
      SELECT 1
      FROM dbo.Dim_Comorbidities d
      WHERE d.comorbidity_name = LTRIM(RTRIM(s.value))
  );

-- Link each encounter to its comorbidities.
INSERT INTO dbo.Encounter_Comorbidities_Bridge (encounter_id, comorbidity_id)
SELECT DISTINCT e.encounter_id, d.comorbidity_id
FROM dbo.Fact_Encounters e
CROSS APPLY STRING_SPLIT(e.comorbidities, ',') s
JOIN dbo.Dim_Comorbidities d
    ON d.comorbidity_name = LTRIM(RTRIM(s.value))
WHERE e.comorbidities IS NOT NULL
  AND LTRIM(RTRIM(s.value)) <> ''
  AND LOWER(LTRIM(RTRIM(s.value))) <> 'none'
  AND NOT EXISTS
  (
      SELECT 1
      FROM dbo.Encounter_Comorbidities_Bridge b
      WHERE b.encounter_id = e.encounter_id
        AND b.comorbidity_id = d.comorbidity_id
  );

-- Fill Contributing Factors dimension (exclude blanks and None).
INSERT INTO dbo.Dim_Contributing_Factors (factor_name)
SELECT DISTINCT LTRIM(RTRIM(s.value))
FROM dbo.Fact_Deaths d
CROSS APPLY STRING_SPLIT(d.contributing_factors, ',') s
WHERE d.contributing_factors IS NOT NULL
  AND LTRIM(RTRIM(s.value)) <> ''
  AND LOWER(LTRIM(RTRIM(s.value))) <> 'none'
  AND NOT EXISTS
  (
      SELECT 1
      FROM dbo.Dim_Contributing_Factors f
      WHERE f.factor_name = LTRIM(RTRIM(s.value))
  );

-- Link each death record to its contributing factors.
INSERT INTO dbo.Death_Contributing_Factors_Bridge (death_record_key, factor_id)
SELECT DISTINCT d.death_record_key, f.factor_id
FROM dbo.Fact_Deaths d
CROSS APPLY STRING_SPLIT(d.contributing_factors, ',') s
JOIN dbo.Dim_Contributing_Factors f
    ON f.factor_name = LTRIM(RTRIM(s.value))
WHERE d.contributing_factors IS NOT NULL
  AND LTRIM(RTRIM(s.value)) <> ''
  AND LOWER(LTRIM(RTRIM(s.value))) <> 'none'
  AND NOT EXISTS
  (
      SELECT 1
      FROM dbo.Death_Contributing_Factors_Bridge b
      WHERE b.death_record_key = d.death_record_key
        AND b.factor_id = f.factor_id
  );
GO
/*=====================================================================
  2. ADD THE REQUIRED FOREIGN KEYS
  Fact_Deaths relationships are checked for orphan keys first.
  Bridge relationships are validated by WITH CHECK.
=====================================================================*/
-- Fact_Deaths -> Fact_Encounters
IF NOT EXISTS
(
    SELECT 1 FROM sys.foreign_keys
    WHERE parent_object_id = OBJECT_ID('dbo.Fact_Deaths')
      AND referenced_object_id = OBJECT_ID('dbo.Fact_Encounters')
)
BEGIN
    IF NOT EXISTS
    (
        SELECT 1
        FROM dbo.Fact_Deaths d
        LEFT JOIN dbo.Fact_Encounters e
            ON e.encounter_id = d.encounter_id
        WHERE d.encounter_id IS NOT NULL
          AND e.encounter_id IS NULL
    )
    BEGIN
        ALTER TABLE dbo.Fact_Deaths WITH CHECK
        ADD CONSTRAINT FK_Fact_Deaths_Fact_Encounters
            FOREIGN KEY (encounter_id)
            REFERENCES dbo.Fact_Encounters(encounter_id);
    END
    ELSE
        PRINT 'FK_Fact_Deaths_Fact_Encounters skipped: orphan encounter_id values exist.';
END;

-- Fact_Deaths -> Dim_Patients
IF NOT EXISTS
(
    SELECT 1 FROM sys.foreign_keys
    WHERE parent_object_id = OBJECT_ID('dbo.Fact_Deaths')
      AND referenced_object_id = OBJECT_ID('dbo.Dim_Patients')
)
BEGIN
    IF NOT EXISTS
    (
        SELECT 1
        FROM dbo.Fact_Deaths d
        LEFT JOIN dbo.Dim_Patients p
            ON p.patient_key = d.patient_key
        WHERE d.patient_key IS NOT NULL
          AND p.patient_key IS NULL
    )
    BEGIN
        ALTER TABLE dbo.Fact_Deaths WITH CHECK
        ADD CONSTRAINT FK_Fact_Deaths_Dim_Patients
            FOREIGN KEY (patient_key)
            REFERENCES dbo.Dim_Patients(patient_key);
    END
    ELSE
        PRINT 'FK_Fact_Deaths_Dim_Patients skipped: orphan patient_key values exist.';
END;

-- Fact_Deaths -> Dim_Hospitals
IF NOT EXISTS
(
    SELECT 1 FROM sys.foreign_keys
    WHERE parent_object_id = OBJECT_ID('dbo.Fact_Deaths')
      AND referenced_object_id = OBJECT_ID('dbo.Dim_Hospitals')
)
BEGIN
    IF NOT EXISTS
    (
        SELECT 1
        FROM dbo.Fact_Deaths d
        LEFT JOIN dbo.Dim_Hospitals h
            ON h.hospital_key = d.hospital_key
        WHERE d.hospital_key IS NOT NULL
          AND h.hospital_key IS NULL
    )
    BEGIN
        ALTER TABLE dbo.Fact_Deaths WITH CHECK
        ADD CONSTRAINT FK_Fact_Deaths_Dim_Hospitals
            FOREIGN KEY (hospital_key)
            REFERENCES dbo.Dim_Hospitals(hospital_key);
    END
    ELSE
        PRINT 'FK_Fact_Deaths_Dim_Hospitals skipped: orphan hospital_key values exist.';
END;
-- Ensure the two bridge tables also have their expected foreign keys.
IF NOT EXISTS
(
    SELECT 1 FROM sys.foreign_keys
    WHERE parent_object_id = OBJECT_ID('dbo.Encounter_Comorbidities_Bridge')
      AND referenced_object_id = OBJECT_ID('dbo.Fact_Encounters')
)
    ALTER TABLE dbo.Encounter_Comorbidities_Bridge WITH CHECK
    ADD CONSTRAINT FK_Encounter_Comorbidities_Fact_Encounters
        FOREIGN KEY (encounter_id)
        REFERENCES dbo.Fact_Encounters(encounter_id);

IF NOT EXISTS
(
    SELECT 1 FROM sys.foreign_keys
    WHERE parent_object_id = OBJECT_ID('dbo.Encounter_Comorbidities_Bridge')
      AND referenced_object_id = OBJECT_ID('dbo.Dim_Comorbidities')
)
    ALTER TABLE dbo.Encounter_Comorbidities_Bridge WITH CHECK
    ADD CONSTRAINT FK_Encounter_Comorbidities_Dim_Comorbidities
        FOREIGN KEY (comorbidity_id)
        REFERENCES dbo.Dim_Comorbidities(comorbidity_id);

IF NOT EXISTS
(
    SELECT 1 FROM sys.foreign_keys
    WHERE parent_object_id = OBJECT_ID('dbo.Death_Contributing_Factors_Bridge')
      AND referenced_object_id = OBJECT_ID('dbo.Fact_Deaths')
)
    ALTER TABLE dbo.Death_Contributing_Factors_Bridge WITH CHECK
    ADD CONSTRAINT FK_Death_Contributing_Factors_Fact_Deaths
        FOREIGN KEY (death_record_key)
        REFERENCES dbo.Fact_Deaths(death_record_key);

IF NOT EXISTS
(
    SELECT 1 FROM sys.foreign_keys
    WHERE parent_object_id = OBJECT_ID('dbo.Death_Contributing_Factors_Bridge')
      AND referenced_object_id = OBJECT_ID('dbo.Dim_Contributing_Factors')
)
    ALTER TABLE dbo.Death_Contributing_Factors_Bridge WITH CHECK
    ADD CONSTRAINT FK_Death_Contributing_Factors_Dim_Factors
        FOREIGN KEY (factor_id)
        REFERENCES dbo.Dim_Contributing_Factors(factor_id);
GO
/*==========================================================================
  3. IMPORTANT CHECK CONSTRAINTS
  Constraints are added only when they do not already exist and the current
  rows satisfy the rule, existing records are never changed by this section.
==========================================================================*/
-- Daily statistics: occupancy rate must be between 0 and 100.
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_Stats_Occupancy' AND parent_object_id = OBJECT_ID('dbo.Fact_Daily_Stats'))
AND NOT EXISTS (SELECT 1 FROM dbo.Fact_Daily_Stats WHERE bed_occupancy_rate < 0 OR bed_occupancy_rate > 100)
    ALTER TABLE dbo.Fact_Daily_Stats WITH CHECK
    ADD CONSTRAINT CK_Stats_Occupancy CHECK (bed_occupancy_rate BETWEEN 0 AND 100);
-- Daily statistics: counts cannot be negative.
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_Stats_Counts' AND parent_object_id = OBJECT_ID('dbo.Fact_Daily_Stats'))
AND NOT EXISTS (SELECT 1 FROM dbo.Fact_Daily_Stats WHERE er_visits < 0 OR admissions_count < 0 OR discharges_count < 0)
    ALTER TABLE dbo.Fact_Daily_Stats WITH CHECK
    ADD CONSTRAINT CK_Stats_Counts CHECK (er_visits >= 0 AND admissions_count >= 0 AND discharges_count >= 0);
-- Daily statistics: a zero-minute wait is valid; negative values are not.
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_Stats_Wait' AND parent_object_id = OBJECT_ID('dbo.Fact_Daily_Stats'))
AND NOT EXISTS (SELECT 1 FROM dbo.Fact_Daily_Stats WHERE avg_wait_time_minutes < 0)
    ALTER TABLE dbo.Fact_Daily_Stats WITH CHECK
    ADD CONSTRAINT CK_Stats_Wait CHECK (avg_wait_time_minutes >= 0);
-- Daily statistics: only the known alert categories are allowed.
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_Stats_Alert' AND parent_object_id = OBJECT_ID('dbo.Fact_Daily_Stats'))
AND NOT EXISTS (SELECT 1 FROM dbo.Fact_Daily_Stats WHERE alert_level IS NOT NULL AND alert_level NOT IN ('Normal','Medium','High','Critical'))
    ALTER TABLE dbo.Fact_Daily_Stats WITH CHECK
    ADD CONSTRAINT CK_Stats_Alert CHECK (alert_level IN ('Normal','Medium','High','Critical'));
-- Daily statistics: occupied + available beds should equal total beds.
-- No UNIQUE constraint is created on (hospital_key, date); source duplicates remain.
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_Stats_Beds' AND parent_object_id = OBJECT_ID('dbo.Fact_Daily_Stats'))
AND NOT EXISTS
(
    SELECT 1 FROM dbo.Fact_Daily_Stats
    WHERE total_beds < 0 OR occupied_beds < 0 OR available_beds < 0
       OR (total_beds IS NOT NULL AND occupied_beds IS NOT NULL
           AND available_beds IS NOT NULL
           AND occupied_beds + available_beds <> total_beds)
)
    ALTER TABLE dbo.Fact_Daily_Stats WITH CHECK
    ADD CONSTRAINT CK_Stats_Beds CHECK
    (
        total_beds >= 0 AND occupied_beds >= 0 AND available_beds >= 0
        AND (total_beds IS NULL OR occupied_beds IS NULL OR available_beds IS NULL
             OR occupied_beds + available_beds = total_beds)
    );
-- Daily statistics: staff count cannot be negative.
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_Stats_Staff' AND parent_object_id = OBJECT_ID('dbo.Fact_Daily_Stats'))
AND NOT EXISTS (SELECT 1 FROM dbo.Fact_Daily_Stats WHERE staff_on_duty < 0)
    ALTER TABLE dbo.Fact_Daily_Stats WITH CHECK
    ADD CONSTRAINT CK_Stats_Staff CHECK (staff_on_duty >= 0);
-- Lab tests: turnaround duration cannot be negative.
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_Lab_Turnaround' AND parent_object_id = OBJECT_ID('dbo.Fact_Lab_Tests'))
AND NOT EXISTS (SELECT 1 FROM dbo.Fact_Lab_Tests WHERE turnaround_hours < 0)
    ALTER TABLE dbo.Fact_Lab_Tests WITH CHECK
    ADD CONSTRAINT CK_Lab_Turnaround CHECK (turnaround_hours >= 0);
-- Lab tests: allow only Yes/No when a value is present.
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_Lab_Retest' AND parent_object_id = OBJECT_ID('dbo.Fact_Lab_Tests'))
AND NOT EXISTS (SELECT 1 FROM dbo.Fact_Lab_Tests WHERE is_retest IS NOT NULL AND is_retest NOT IN ('Yes','No'))
    ALTER TABLE dbo.Fact_Lab_Tests WITH CHECK
    ADD CONSTRAINT CK_Lab_Retest CHECK (is_retest IN ('Yes','No'));
-- Hospitals: bed counts and hospital type must be valid.
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_Hosp_Beds' AND parent_object_id = OBJECT_ID('dbo.Dim_Hospitals'))
AND NOT EXISTS (SELECT 1 FROM dbo.Dim_Hospitals WHERE total_beds <= 0 OR icu_beds < 0 OR icu_beds > total_beds)
    ALTER TABLE dbo.Dim_Hospitals WITH CHECK
    ADD CONSTRAINT CK_Hosp_Beds CHECK (total_beds > 0 AND icu_beds >= 0 AND icu_beds <= total_beds);
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_Hosp_Type' AND parent_object_id = OBJECT_ID('dbo.Dim_Hospitals'))
AND NOT EXISTS (SELECT 1 FROM dbo.Dim_Hospitals WHERE hospital_type IS NOT NULL AND hospital_type NOT IN ('General','Private','Specialized','Public','Teaching'))
    ALTER TABLE dbo.Dim_Hospitals WITH CHECK
    ADD CONSTRAINT CK_Hosp_Type CHECK (hospital_type IN ('General','Private','Specialized','Public','Teaching'));
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_Hosp_Referral' AND parent_object_id = OBJECT_ID('dbo.Dim_Hospitals'))
AND NOT EXISTS (SELECT 1 FROM dbo.Dim_Hospitals WHERE is_referral_center IS NOT NULL AND is_referral_center NOT IN ('Yes','No','Partially','Unknown'))
    ALTER TABLE dbo.Dim_Hospitals WITH CHECK
    ADD CONSTRAINT CK_Hosp_Referral CHECK (is_referral_center IN ('Yes','No','Partially','Unknown'));
-- Encounter and ICU discharge dates cannot be earlier than their admission dates.
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_Encounter_Dates' AND parent_object_id = OBJECT_ID('dbo.Fact_Encounters'))
AND NOT EXISTS (SELECT 1 FROM dbo.Fact_Encounters WHERE discharge_date < admission_date)
    ALTER TABLE dbo.Fact_Encounters WITH CHECK
    ADD CONSTRAINT CK_Encounter_Dates CHECK (discharge_date IS NULL OR discharge_date >= admission_date);
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_ICU_Dates' AND parent_object_id = OBJECT_ID('dbo.Fact_ICU_Admissions'))
AND NOT EXISTS (SELECT 1 FROM dbo.Fact_ICU_Admissions WHERE icu_discharge_dt < icu_admission_dt)
    ALTER TABLE dbo.Fact_ICU_Admissions WITH CHECK
    ADD CONSTRAINT CK_ICU_Dates CHECK (icu_discharge_dt IS NULL OR icu_discharge_dt >= icu_admission_dt);
-- Hospitals: occupied and available beds must match the total bed count.
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_Hosp_Bed_Allocation' AND parent_object_id = OBJECT_ID('dbo.Dim_Hospitals'))
AND NOT EXISTS
(
    SELECT 1
    FROM dbo.Dim_Hospitals
    WHERE occupied_beds < 0
       OR available_beds < 0
       OR occupied_beds + available_beds <> total_beds
       OR occupancy_rate < 0
       OR occupancy_rate > 100
)
    ALTER TABLE dbo.Dim_Hospitals WITH CHECK
    ADD CONSTRAINT CK_Hosp_Bed_Allocation CHECK
    (
        occupied_beds >= 0
        AND available_beds >= 0
        AND occupied_beds + available_beds = total_beds
        AND occupancy_rate BETWEEN 0 AND 100
    );
-- Encounters: Still Admitted records must not have a discharge date.
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_Encounter_Status_Discharge' AND parent_object_id = OBJECT_ID('dbo.Fact_Encounters'))
AND NOT EXISTS
(
    SELECT 1
    FROM dbo.Fact_Encounters
    WHERE outcome IS NULL
       OR (outcome = 'Still Admitted' AND discharge_date IS NOT NULL)
       OR (outcome <> 'Still Admitted' AND discharge_date IS NULL)
)
    ALTER TABLE dbo.Fact_Encounters WITH CHECK
    ADD CONSTRAINT CK_Encounter_Status_Discharge CHECK
    (
        outcome IS NOT NULL
        AND
        (
            (outcome = 'Still Admitted' AND discharge_date IS NULL)
            OR (outcome <> 'Still Admitted' AND discharge_date IS NOT NULL)
        )
    );
-- ICU: ventilation and dialysis days cannot exceed the ICU stay.
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_ICU_Duration' AND parent_object_id = OBJECT_ID('dbo.Fact_ICU_Admissions'))
AND NOT EXISTS
(
    SELECT 1
    FROM dbo.Fact_ICU_Admissions
    WHERE icu_los_days < 0
       OR ventilation_days < 0
       OR dialysis_days < 0
       OR ventilation_days > icu_los_days
       OR dialysis_days > icu_los_days
)
    ALTER TABLE dbo.Fact_ICU_Admissions WITH CHECK
    ADD CONSTRAINT CK_ICU_Duration CHECK
    (
        icu_los_days >= 0
        AND ventilation_days >= 0
        AND dialysis_days >= 0
        AND ventilation_days <= icu_los_days
        AND dialysis_days <= icu_los_days
    );
GO
-- Check Constraint Status
SELECT
    name AS constraint_name,
    OBJECT_NAME(parent_object_id) AS table_name,
    is_disabled,
    is_not_trusted
FROM sys.check_constraints
ORDER BY table_name, constraint_name;
GO
/*=====================================================================
  4. FINAL VALIDATION
=====================================================================*/
-- Row counts (compare these with the cleaned workbook).
SELECT 'Dim_Hospitals' AS table_name, COUNT(*) AS row_count FROM dbo.Dim_Hospitals
UNION ALL SELECT 'Dim_Patients', COUNT(*) FROM dbo.Dim_Patients
UNION ALL SELECT 'Dim_Departments', COUNT(*) FROM dbo.Dim_Departments
UNION ALL SELECT 'Dim_Staff', COUNT(*) FROM dbo.Dim_Staff
UNION ALL SELECT 'Bridge_Hospital_Departments', COUNT(*) FROM dbo.Bridge_Hospital_Departments
UNION ALL SELECT 'Fact_Encounters', COUNT(*) FROM dbo.Fact_Encounters
UNION ALL SELECT 'Fact_Appointments', COUNT(*) FROM dbo.Fact_Appointments
UNION ALL SELECT 'Fact_Lab_Tests', COUNT(*) FROM dbo.Fact_Lab_Tests
UNION ALL SELECT 'Fact_Treatments', COUNT(*) FROM dbo.Fact_Treatments
UNION ALL SELECT 'Fact_ICU_Admissions', COUNT(*) FROM dbo.Fact_ICU_Admissions
UNION ALL SELECT 'Fact_Deaths', COUNT(*) FROM dbo.Fact_Deaths
UNION ALL SELECT 'Fact_Daily_Stats', COUNT(*) FROM dbo.Fact_Daily_Stats
UNION ALL SELECT 'Dim_Comorbidities', COUNT(*) FROM dbo.Dim_Comorbidities
UNION ALL SELECT 'Encounter_Comorbidities_Bridge', COUNT(*) FROM dbo.Encounter_Comorbidities_Bridge
UNION ALL SELECT 'Dim_Contributing_Factors', COUNT(*) FROM dbo.Dim_Contributing_Factors
UNION ALL SELECT 'Death_Contributing_Factors_Bridge', COUNT(*) FROM dbo.Death_Contributing_Factors_Bridge;
-- List all foreign keys relationships and their status in the Healthcare database.
SELECT
    fk.name AS foreign_key_name,
    OBJECT_NAME(fk.parent_object_id) AS child_table,
    pc.name AS child_column,
    OBJECT_NAME(fk.referenced_object_id) AS parent_table,
    rc.name AS parent_column,
    fk.is_disabled,
    fk.is_not_trusted
FROM sys.foreign_keys fk
JOIN sys.foreign_key_columns fkc
    ON fkc.constraint_object_id = fk.object_id
JOIN sys.columns pc
    ON pc.object_id = fkc.parent_object_id
   AND pc.column_id = fkc.parent_column_id
JOIN sys.columns rc
    ON rc.object_id = fkc.referenced_object_id
   AND rc.column_id = fkc.referenced_column_id
ORDER BY child_table, foreign_key_name;
-- Fact_Deaths must match a valid encounter, patient and hospital.
-- Expected result: zero rows.
SELECT
    d.death_record_key,
    d.encounter_id,
    d.patient_key,
    d.hospital_key
FROM dbo.Fact_Deaths d
LEFT JOIN dbo.Fact_Encounters e
    ON e.encounter_id = d.encounter_id
LEFT JOIN dbo.Dim_Patients p
    ON p.patient_key = d.patient_key
LEFT JOIN dbo.Dim_Hospitals h
    ON h.hospital_key = d.hospital_key
WHERE e.encounter_id IS NULL
   OR p.patient_key IS NULL
   OR h.hospital_key IS NULL
   OR d.patient_key <> e.patient_key
   OR d.hospital_key <> e.hospital_key;
-- Death dates earlier than the related encounter admission date.
-- These rows are reported for review; no source data is changed.
SELECT
    d.death_record_key,
    d.encounter_id,
    d.date_of_death,
    e.admission_date,
    e.discharge_date
FROM dbo.Fact_Deaths d
JOIN dbo.Fact_Encounters e
    ON e.encounter_id = d.encounter_id
WHERE d.date_of_death < e.admission_date;
-- Death dates later than the related encounter discharge date.
SELECT
    d.death_record_key,
    d.encounter_id,
    d.date_of_death,
    e.admission_date,
    e.discharge_date
FROM dbo.Fact_Deaths d
JOIN dbo.Fact_Encounters e
    ON e.encounter_id = d.encounter_id
WHERE e.discharge_date IS NOT NULL
  AND d.date_of_death > e.discharge_date;
-- Encounters marked as Deceased but without a matching Death record.
SELECT
    e.encounter_id,
    e.patient_key,
    e.hospital_key,
    e.admission_date,
    e.discharge_date
FROM dbo.Fact_Encounters e
WHERE e.outcome = 'Deceased'
  AND NOT EXISTS
  (
      SELECT 1
      FROM dbo.Fact_Deaths d
      WHERE d.encounter_id = e.encounter_id
  );
-- ICU records marked as deceased but without a matching Death record.
SELECT
    i.icu_id,
    i.encounter_id,
    i.patient_key,
    i.hospital_key
FROM dbo.Fact_ICU_Admissions i
WHERE i.is_deceased = 1
  AND NOT EXISTS
  (
      SELECT 1
      FROM dbo.Fact_Deaths d
      WHERE d.encounter_id = i.encounter_id
  );
-- Report repeated hospital/date combinations. Do not delete source rows here.
-- In the current workbook, 100 groups are exact repeats apart from daily_stat_key.
-- Handle those repeated rows in a separate Power BI/Power Query reporting step.
SELECT hospital_key, [date], COUNT(*) AS records_for_hospital_date
FROM dbo.Fact_Daily_Stats
GROUP BY hospital_key, [date]
HAVING COUNT(*) > 1
ORDER BY records_for_hospital_date DESC, hospital_key, [date];
GO
/*=====================================================================
  5. ANALYTICAL VIEWS
=====================================================================*/
-- 1) One row per encounter, enriched with hospital and department names.
CREATE OR ALTER VIEW dbo.vw_Encounter_Summary
AS
SELECT
    e.encounter_id,
    e.patient_key,
    e.hospital_key,
    h.hospital_name,
    h.country,
    e.department_id,
    dep.department_name,
    e.admission_date,
    e.discharge_date,
    CASE
        WHEN e.discharge_date >= e.admission_date
            THEN DATEDIFF(DAY, e.admission_date, e.discharge_date)
        ELSE NULL
    END AS los_days,
    e.diagnosis,
    e.severity,
    e.insurance_type,
    CAST(e.total_bill_usd AS DECIMAL(18,2)) AS total_bill_usd,
    e.readmission_flag,
    e.outcome
FROM dbo.Fact_Encounters e
JOIN dbo.Dim_Hospitals h
    ON h.hospital_key = e.hospital_key
LEFT JOIN dbo.Dim_Departments dep
    ON dep.department_id = e.department_id;
GO

-- 2) One row per lab test, with a reusable test group and clean retest flag.
CREATE OR ALTER VIEW dbo.vw_Lab_Summary
AS
SELECT
    l.lab_test_key,
    l.test_id,
    l.encounter_id,
    l.patient_key,
    l.hospital_key,
    h.hospital_name,
    h.hospital_type,
    l.test_date,
    l.test_type,
    CASE
        WHEN l.test_type IN ('CBC','Glucose','Kidney Function') THEN 'Numeric'
        ELSE 'Descriptive'
    END AS test_group,
    l.result,
    -- TRY_CAST returns NULL instead of an error if a value is not numeric.
    CASE
        WHEN l.test_type IN ('CBC','Glucose','Kidney Function')
            THEN TRY_CAST(l.test_value AS DECIMAL(10,2))
        ELSE NULL
    END AS test_value_clean,
    l.unit,
    l.reason_for_test,
    CAST(l.turnaround_hours AS DECIMAL(10,2)) AS turnaround_hours,
    l.is_retest,
    CASE
        WHEN l.is_retest = 'Yes' THEN 1
        WHEN l.is_retest = 'No' THEN 0
        ELSE NULL
    END AS retest_flag
FROM dbo.Fact_Lab_Tests l
JOIN dbo.Dim_Hospitals h
    ON h.hospital_key = l.hospital_key;
GO

-- 3) Hospital encounter performance (does not use Fact_Daily_Stats).
CREATE OR ALTER VIEW dbo.vw_Hospital_Encounter_Performance
AS
SELECT
    h.hospital_key,
    h.hospital_name,
    h.hospital_type,
    h.country,
    h.city,
    COUNT(e.encounter_id) AS total_encounters,
    CAST(ISNULL(SUM(e.total_bill_usd), 0) AS DECIMAL(18,2)) AS total_billed_amount,
    CAST(AVG(e.total_bill_usd) AS DECIMAL(18,2)) AS average_encounter_bill
FROM dbo.Dim_Hospitals h
LEFT JOIN dbo.Fact_Encounters e
    ON e.hospital_key = h.hospital_key
GROUP BY
    h.hospital_key, h.hospital_name, h.hospital_type,
    h.country, h.city;
GO

-- 4) Encounter mortality percentage by hospital.
-- The percentage uses Encounters.outcome. Death records are shown separately,
-- because the current source data contains some missing/inconsistent Death rows.
CREATE OR ALTER VIEW dbo.vw_Mortality_By_Hospital
AS
WITH EncounterCounts AS
(
    SELECT
        hospital_key,
        COUNT(*) AS total_encounters,
        SUM(CASE WHEN outcome = 'Deceased' THEN 1 ELSE 0 END) AS deceased_encounters
    FROM dbo.Fact_Encounters
    GROUP BY hospital_key
),
DeathCounts AS
(
    SELECT hospital_key, COUNT(*) AS death_records
    FROM dbo.Fact_Deaths
    GROUP BY hospital_key
)
SELECT
    h.hospital_key,
    h.hospital_name,
    h.country,
    ISNULL(e.total_encounters, 0) AS total_encounters,
    ISNULL(e.deceased_encounters, 0) AS deceased_encounters,
    ISNULL(d.death_records, 0) AS death_records,
    CAST
    (
        100.0 * ISNULL(e.deceased_encounters, 0)
        / NULLIF(e.total_encounters, 0)
        AS DECIMAL(10,2)
    ) AS encounter_mortality_pct
FROM dbo.Dim_Hospitals h
LEFT JOIN EncounterCounts e
    ON e.hospital_key = h.hospital_key
LEFT JOIN DeathCounts d
    ON d.hospital_key = h.hospital_key;
GO

-- 5) Comorbidity analysis at one row per comorbidity.
CREATE OR ALTER VIEW dbo.vw_Comorbidity_Analysis
AS
SELECT
    c.comorbidity_id,
    c.comorbidity_name,
    COUNT(DISTINCT e.encounter_id) AS encounters,
    CAST(AVG(CAST(
        CASE WHEN e.discharge_date >= e.admission_date
             THEN DATEDIFF(DAY, e.admission_date, e.discharge_date)
        END AS DECIMAL(10,2))) AS DECIMAL(10,2)) AS average_los_days,
    COUNT(DISTINCT d.death_record_key) AS death_records
FROM dbo.Dim_Comorbidities c
JOIN dbo.Encounter_Comorbidities_Bridge b
    ON b.comorbidity_id = c.comorbidity_id
JOIN dbo.Fact_Encounters e
    ON e.encounter_id = b.encounter_id
LEFT JOIN dbo.Fact_Deaths d
    ON d.encounter_id = e.encounter_id
GROUP BY c.comorbidity_id, c.comorbidity_name;
GO

-- 6) Contributing-factor frequency (keep/use only if this analysis is in scope).
CREATE OR ALTER VIEW dbo.vw_Contributing_Factor_Analysis
AS
SELECT
    f.factor_id,
    f.factor_name,
    COUNT(DISTINCT b.death_record_key) AS death_records
FROM dbo.Dim_Contributing_Factors f
JOIN dbo.Death_Contributing_Factors_Bridge b
    ON b.factor_id = f.factor_id
GROUP BY f.factor_id, f.factor_name;
GO

-- Confirm that the analytical views can be queried.
SELECT 'vw_Encounter_Summary' AS view_name, COUNT(*) AS row_count FROM dbo.vw_Encounter_Summary
UNION ALL SELECT 'vw_Lab_Summary', COUNT(*) FROM dbo.vw_Lab_Summary
UNION ALL SELECT 'vw_Hospital_Encounter_Performance', COUNT(*) FROM dbo.vw_Hospital_Encounter_Performance
UNION ALL SELECT 'vw_Mortality_By_Hospital', COUNT(*) FROM dbo.vw_Mortality_By_Hospital
UNION ALL SELECT 'vw_Comorbidity_Analysis', COUNT(*) FROM dbo.vw_Comorbidity_Analysis
UNION ALL SELECT 'vw_Contributing_Factor_Analysis', COUNT(*) FROM dbo.vw_Contributing_Factor_Analysis;

-- Final list of the six analytical views created/maintained by this script.
SELECT name AS view_name
FROM sys.views
WHERE name IN
(
    'vw_Encounter_Summary',
    'vw_Lab_Summary',
    'vw_Hospital_Encounter_Performance',
    'vw_Mortality_By_Hospital',
    'vw_Comorbidity_Analysis',
    'vw_Contributing_Factor_Analysis'
)
ORDER BY name;
GO
/*=====================================================================
  6. SQL ANALYSIS QUERIES
=====================================================================*/
/*------------------------------
  Hospital Analysis
------------------------------*/
-- 1. Hospital types distribution.
SELECT hospital_type, COUNT(*) AS hospitals
FROM dbo.Dim_Hospitals
GROUP BY hospital_type
ORDER BY hospitals DESC;
-- 2. Top 10 cities by hospital count.
SELECT TOP 10 country, city, COUNT(*) AS hospitals
FROM dbo.Dim_Hospitals
GROUP BY country, city
ORDER BY hospitals DESC;
-- 3. Average rating by hospital type.
SELECT hospital_type, ROUND(AVG(rating), 2) AS average_rating
FROM dbo.Dim_Hospitals
GROUP BY hospital_type
ORDER BY average_rating DESC;
-- 4. Compare each hospital's average bill with the country average.
WITH HospitalAverage AS
(
    SELECT
        h.hospital_key,
        h.hospital_name,
        h.country,
        AVG(e.total_bill_usd) AS hospital_average_bill
    FROM dbo.Dim_Hospitals h
    JOIN dbo.Fact_Encounters e
        ON e.hospital_key = h.hospital_key
    GROUP BY h.hospital_key, h.hospital_name, h.country
),
CountryAverage AS
(
    SELECT
        h.country,
        AVG(e.total_bill_usd) AS country_average_bill
    FROM dbo.Dim_Hospitals h
    JOIN dbo.Fact_Encounters e
        ON e.hospital_key = h.hospital_key
    GROUP BY h.country
)
SELECT
    ha.hospital_name,
    ha.country,
    CAST(ha.hospital_average_bill AS DECIMAL(18,2)) AS hospital_average_bill,
    CAST(ca.country_average_bill AS DECIMAL(18,2)) AS country_average_bill
FROM HospitalAverage ha
JOIN CountryAverage ca
    ON ca.country = ha.country
WHERE ha.hospital_average_bill > ca.country_average_bill
ORDER BY ha.hospital_average_bill DESC;

/*------------------------------
  Patient & Encounter Analysis
------------------------------*/
-- 5. Average length of stay by department.
SELECT
    d.department_name,
    CAST(AVG(CAST(DATEDIFF(DAY, e.admission_date, e.discharge_date) AS DECIMAL(10,2))) AS DECIMAL(10,2)) AS average_los_days
FROM dbo.Fact_Encounters e
JOIN dbo.Dim_Departments d
    ON d.department_id = e.department_id
WHERE e.discharge_date >= e.admission_date
GROUP BY d.department_name
ORDER BY average_los_days DESC;
-- 6. Total encounters and billed amount by insurance type.
SELECT
    insurance_type,
    COUNT(*) AS total_encounters,
    CAST(SUM(total_bill_usd) AS DECIMAL(18,2)) AS total_billed_amount
FROM dbo.Fact_Encounters
GROUP BY insurance_type
ORDER BY total_billed_amount DESC;
-- 7. Find encounters with bills above the overall average bill.
SELECT
    encounter_id,
    patient_key,
    hospital_key,
    diagnosis,
    total_bill_usd
FROM dbo.Fact_Encounters
WHERE total_bill_usd >
(
    SELECT AVG(total_bill_usd)
    FROM dbo.Fact_Encounters
);
-- 8. Number each patient's encounters chronologically.
SELECT
    patient_key,
    encounter_id,
    admission_date,
    diagnosis,
    total_bill_usd,
    ROW_NUMBER() OVER
    (
        PARTITION BY patient_key
        ORDER BY admission_date, encounter_id
    ) AS visit_number
FROM dbo.Fact_Encounters;
-- 9. Compare each encounter bill with its hospital's average bill.
SELECT
    encounter_id,
    hospital_key,
    diagnosis,
    total_bill_usd,
    CAST(AVG(total_bill_usd) OVER (PARTITION BY hospital_key) AS DECIMAL(18,2)) AS hospital_average_bill,
    CAST(total_bill_usd - AVG(total_bill_usd) OVER (PARTITION BY hospital_key) AS DECIMAL(18,2)) AS difference_from_hospital_average
FROM dbo.Fact_Encounters;
-- 10. Rank hospitals by total billed amount.
SELECT
    h.hospital_key,
    h.hospital_name,
    SUM(e.total_bill_usd) AS total_billed_amount,
    RANK() OVER (ORDER BY SUM(e.total_bill_usd) DESC) AS billed_amount_rank
FROM dbo.Dim_Hospitals h
JOIN dbo.Fact_Encounters e
    ON e.hospital_key = h.hospital_key
GROUP BY h.hospital_key, h.hospital_name;
-- 11. Encounter billed amount and ICU billed amount by hospital.
-- Each fact table is aggregated separately to avoid row multiplication.
WITH EncounterBilling AS
(
    SELECT hospital_key, SUM(total_bill_usd) AS encounter_billed_amount
    FROM dbo.Fact_Encounters
    GROUP BY hospital_key
),
ICUBilling AS
(
    SELECT hospital_key, SUM(icu_bill_usd) AS icu_billed_amount
    FROM dbo.Fact_ICU_Admissions
    GROUP BY hospital_key
)
SELECT
    h.hospital_key,
    h.hospital_name,
    ISNULL(eb.encounter_billed_amount, 0) AS encounter_billed_amount,
    ISNULL(ib.icu_billed_amount, 0) AS icu_billed_amount
FROM dbo.Dim_Hospitals h
LEFT JOIN EncounterBilling eb
    ON eb.hospital_key = h.hospital_key
LEFT JOIN ICUBilling ib
    ON ib.hospital_key = h.hospital_key
ORDER BY encounter_billed_amount DESC;
-- 12. Encounter count and billed amount by department.
SELECT
    d.department_id,
    d.department_name,
    COUNT(e.encounter_id) AS total_encounters,
    CAST(ISNULL(SUM(e.total_bill_usd), 0) AS DECIMAL(18,2)) AS total_billed_amount
FROM dbo.Dim_Departments d
LEFT JOIN dbo.Fact_Encounters e
    ON e.department_id = d.department_id
GROUP BY d.department_id, d.department_name
ORDER BY total_billed_amount DESC;
/*------------------------------
  Laboratory, Treatment & ICU Analysis
------------------------------*/
-- 13. Retest percentage by test type (unknown values are excluded from denominator).
SELECT
    test_type,
    COUNT(*) AS total_tests,
    ROUND
    (
        100.0 * SUM(CASE WHEN is_retest = 'Yes' THEN 1.0 ELSE 0 END)
        / NULLIF(COUNT(CASE WHEN is_retest IN ('Yes','No') THEN 1 END), 0),
        2
    ) AS retest_percentage
FROM dbo.Fact_Lab_Tests
GROUP BY test_type
ORDER BY total_tests DESC;
-- 14. Average turnaround hours by test type.
SELECT test_type, ROUND(AVG(turnaround_hours), 2) AS average_turnaround_hours
FROM dbo.Fact_Lab_Tests
GROUP BY test_type
ORDER BY average_turnaround_hours DESC;
-- 15. Treatment types ranked by average effectiveness estimate.
SELECT
    treatment_type,
    COUNT(*) AS treatment_records,
    ROUND(AVG(effectiveness_estimate), 2) AS average_effectiveness_estimate
FROM dbo.Fact_Treatments
GROUP BY treatment_type
ORDER BY average_effectiveness_estimate DESC;
-- 16. ICU admissions and average ICU stay by hospital.
SELECT
    h.hospital_key,
    h.hospital_name,
    COUNT(i.icu_record_key) AS icu_admissions,
    ROUND(AVG(i.icu_los_days), 2) AS average_icu_los_days,
    CAST(ISNULL(SUM(i.icu_bill_usd), 0) AS DECIMAL(18,2)) AS total_icu_billed_amount
FROM dbo.Dim_Hospitals h
LEFT JOIN dbo.Fact_ICU_Admissions i
    ON i.hospital_key = h.hospital_key
GROUP BY h.hospital_key, h.hospital_name
ORDER BY icu_admissions DESC;
/*------------------------------
  Appointment Analysis
------------------------------*/
-- 17. Appointment status distribution.
SELECT
    appointment_status,
    COUNT(*) AS appointments,
    ROUND(100.0 * COUNT(*) / NULLIF((SELECT COUNT(*) FROM dbo.Fact_Appointments), 0), 2) AS percentage_of_appointments
FROM dbo.Fact_Appointments
GROUP BY appointment_status
ORDER BY appointments DESC;
/*==================================
  SQL Code Completed, Thank You! ;)
==================================*/