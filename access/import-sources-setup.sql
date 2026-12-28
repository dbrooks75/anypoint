-- Setup for the ImportSources module. Access runs one statement at a time and doesn't accept comments:
-- paste each statement (not the -- lines) into its own query in SQL View and run it once, in this order.

-- 1. Log table
CREATE TABLE ConversionLog (
    LogId AUTOINCREMENT CONSTRAINT PK_ConversionLog PRIMARY KEY,
    RunId TEXT(20),
    StartedAt DATETIME,
    FinishedAt DATETIME,
    SourceType TEXT(20),
    SourceFile TEXT(255),
    SourceSheet TEXT(100),
    FileModified DATETIME,
    TargetTable TEXT(100),
    RowsDeleted LONG,
    RowsImported LONG,
    Status TEXT(20),
    ErrorNumber LONG,
    Message MEMO
);

-- 2. New ImportFileList columns (blank SourceType means CSV)
ALTER TABLE ImportFileList ADD COLUMN SourceType TEXT(20);

ALTER TABLE ImportFileList ADD COLUMN SheetName TEXT(100);

-- 3. Excel sources, one per sheet. * stands for the as-of date, so the names don't change at cutover.
INSERT INTO ImportFileList (SourcePath, FileName, DestTable, SourceType, SheetName)
VALUES ("C:\Users\andrew.3196434\OneDrive - Infosys Limited\Documents\Source Data\Elevator\", "*Elevator_Service_Payment_Classification*.xlsx", "ESCLicenseFee", "Excel", "1 ESC License Fee");

INSERT INTO ImportFileList (SourcePath, FileName, DestTable, SourceType, SheetName)
VALUES ("C:\Users\andrew.3196434\OneDrive - Infosys Limited\Documents\Source Data\Elevator\", "*Elevator_Service_Payment_Classification*.xlsx", "ESCLateFee", "Excel", "2 ESC Late Fee");

INSERT INTO ImportFileList (SourcePath, FileName, DestTable, SourceType, SheetName)
VALUES ("C:\Users\andrew.3196434\OneDrive - Infosys Limited\Documents\Source Data\Elevator\", "*Elevator_Service_Payment_Classification*.xlsx", "ESCPermitFee", "Excel", "3 ESC 1pct Permit Fee");

INSERT INTO ImportFileList (SourcePath, FileName, DestTable, SourceType, SheetName)
VALUES ("C:\Users\andrew.3196434\OneDrive - Infosys Limited\Documents\Source Data\Elevator\", "*Elevator_Service_Payment_Classification*.xlsx", "ESCReinspectionFee", "Excel", "4 ESC Reinspection Fee");

INSERT INTO ImportFileList (SourcePath, FileName, DestTable, SourceType, SheetName)
VALUES ("C:\Users\andrew.3196434\OneDrive - Infosys Limited\Documents\Source Data\Elevator\", "*Elevator_Service_Payment_Classification*.xlsx", "ESCOvertime", "Excel", "5 ESC Overtime");

INSERT INTO ImportFileList (SourcePath, FileName, DestTable, SourceType, SheetName)
VALUES ("C:\Users\andrew.3196434\OneDrive - Infosys Limited\Documents\Source Data\Elevator\", "*Permit_Payment_Serial_Elevator_Check*.xlsx", "PaymentSerialElevator", "Excel", "Payment_Serial_Elevator");

INSERT INTO ImportFileList (SourcePath, FileName, DestTable, SourceType, SheetName)
VALUES ("C:\Users\andrew.3196434\OneDrive - Infosys Limited\Documents\Source Data\Elevator\", "*Elevator_Distinct_Locations*.xlsx", "ElevatorLocationMap", "Excel", "Elevator_Location_Map");

-- 4. Check: should list the 7 Excel rows
SELECT * FROM ImportFileList WHERE SourceType = "Excel";

-- After a run: anything that failed or had warnings
SELECT * FROM ConversionLog WHERE Status <> "Success" ORDER BY LogId DESC;
