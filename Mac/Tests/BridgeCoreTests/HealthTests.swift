import XCTest
@testable import BridgeCore
final class HealthTests:XCTestCase {
    func record(model:Int64?=19,brand:Int64?=1,database:String="WTHealth",id:String="r",start:Double=1_794_944_399,
                values:[MeasurementValue]?=nil,category:String="0",end:Double?=nil,position:String?=nil)->MeasurementRecord {
        var metadata=["ZCATEGORY":category]
        if let position {metadata["ZPOSITION"]=position}
        return MeasurementRecord(id:id,profileID:"17",kind:database=="vasistas" ? "interval":"measurement",start:start,end:end ?? start,modified:nil,timezone:nil,sessionID:nil,
            values:values ?? [Extractor.value("100",metric:"quantity.weight",unit:"kg",field:"weight")],metadata:metadata,
            source:Provenance(database:database,databaseIdentity:"db",entity:"test",sourceRecordID:id,brand:brand,deviceModel:model,deviceID:nil,deviceType:nil,bundleIdentifier:nil,firmware:nil,origin:"not-trusted"))
    }
    func testDeviceFilter() {
        XCTAssertEqual(HealthPublisher.project([record()]).count,1)
        for r in [record(model:1051),record(model:1058),record(model:nil),record(model:999),record(brand:22),record(brand:nil)] {XCTAssertTrue(HealthPublisher.project([r]).isEmpty)}
        XCTAssertEqual(HealthPublisher.project([record(model:63,brand:0)]).count,1)
        XCTAssertNotNil(HealthSnapshot.devices[64])
        XCTAssertNil(HealthSnapshot.devices[1051])
    }
    func testOnlySupportedMeasurementsAndPriority() {
        let unsupported=record(values:[Extractor.value("7.0",metric:"quantity.pulseWaveVelocity",unit:"m/s",field:"pwv"),Extractor.value("80",metric:"quantity.cardioEfficiency",unit:"/100",field:"score")])
        XCTAssertTrue(HealthPublisher.project([unsupported]).isEmpty)
        let first=record(database:"Measure",id:"m",values:[Extractor.value("101",metric:"quantity.weight",unit:"kg",field:"weight")])
        let output=HealthPublisher.project([first,record()]);XCTAssertEqual(output.count,1);XCTAssertEqual(output[0].value,100)
        let correction=HealthPublisher.project([record(values:[Extractor.value("102",metric:"quantity.weight",unit:"kg",field:"weight")])])
        XCTAssertEqual(output[0].id,correction[0].id)
    }
    func testSleepAndHRV() {
        let r=record(model:63,brand:0,database:"vasistas",values:[
            Extractor.value("2",metric:"interval.sleepStage",unit:nil,field:"ZSLEEPLEVEL"),
            Extractor.value("45",metric:"interval.hrvRMSSD1",unit:"ms",field:"RMSSD"),
            Extractor.value("48",metric:"interval.hrvSDNN1",unit:"ms",field:"SDNN")],category:"1",end:1_794_944_459)
        let output=HealthPublisher.project([r]);XCTAssertEqual(Set(output.map(\.metric)),[.sleepAnalysis,.heartRateVariabilitySDNN])
        XCTAssertEqual(output.first{$0.metric == .heartRateVariabilitySDNN}!.value,0.048)
    }
    func testEnvelopeIntegrityAndInvalidSamples()throws {
        let records=HealthPublisher.project([record()])
        let snapshot=HealthSnapshot(format:HealthSnapshot.formatName,version:1,profileID:"17",revision:1,publishedAt:Date().timeIntervalSince1970,recordsSHA256:HealthSnapshot.hash(try HealthSnapshot.encoded(records)),records:records)
        try snapshot.validate()
        let corrupt=HealthSnapshot(format:snapshot.format,version:1,profileID:"17",revision:1,publishedAt:0,recordsSHA256:"bad",records:records)
        XCTAssertThrowsError(try corrupt.validate())
        XCTAssertTrue(HealthPublisher.project([record(values:[Extractor.value("nan",metric:"quantity.weight",unit:"kg",field:"weight")])]).isEmpty)
        XCTAssertTrue(HealthPublisher.project([record(values:[Extractor.value("9999",metric:"quantity.heartRate",unit:"bpm",field:"hr")])]).isEmpty)
    }
    func testBloodPressurePair() {
        let r=record(values:[Extractor.value("120",metric:"quantity.bloodPressureSystolic",unit:"mmHg",field:"sys"),Extractor.value("80",metric:"quantity.bloodPressureDiastolic",unit:"mmHg",field:"dia")])
        let output=HealthPublisher.project([r]);XCTAssertEqual(output.count,1);XCTAssertEqual(output[0].metric,.bloodPressure);XCTAssertEqual(output[0].secondValue,80)
    }
    func testWholeBodyAndSegmentalPositions() {
        let t1:Double=1_794_944_399, t2:Double=1_794_944_459, t3:Double=1_794_944_519
        let wholeLegs=record(id:"legs",start:t1,values:[Extractor.value("76.81",metric:"quantity.fatFreeMass",unit:"kg",field:"WTQuantityType.fatFreeMass",metadata:["ZPOSITION":"6"])],position:"6")
        let wholeHandle=record(id:"handle",start:t2,values:[Extractor.value("76.34",metric:"quantity.fatFreeMass",unit:"kg",field:"WTQuantityType.fatFreeMass")],position:"7")
        let projectedLean=HealthPublisher.project([wholeLegs,wholeHandle])
        XCTAssertEqual(projectedLean.count,2)
        XCTAssertEqual(Set(projectedLean.map(\.metric)),[.leanBodyMass])
        XCTAssertEqual(projectedLean.first{$0.start==t1}?.value,76.81)
        XCTAssertEqual(projectedLean.first{$0.start==t1}?.id,stableID(["17","leanBodyMass",String(t1),String(t1),"0"]))
        XCTAssertEqual(projectedLean.first{$0.start==t2}?.value,76.34)
        XCTAssertEqual(projectedLean.first{$0.start==t2}?.id,stableID(["17","leanBodyMass",String(t2),String(t2),"0"]))

        // Segmental native fields are always rejected even with whole-body positions, and cannot shadow whole-body values.
        for field in ["WTQuantityType.fatFreeMassSegment","WTQuantityType.fatMassSegment","WTQuantityType.fatMassSegmentPercentage","WTQuantityType.muscleMassSegment"] {
            for pos in ["0","6","2","12"] {
                let seg=record(id:field+pos,values:[Extractor.value("12.93",metric:"quantity.fatFreeMass",unit:"kg",field:field,metadata:["ZPOSITION":pos])],position:pos)
                XCTAssertTrue(HealthPublisher.project([seg]).isEmpty)
            }
        }
        let mixed=record(id:"mixed",start:t1,values:[
            Extractor.value("12.93",metric:"quantity.fatFreeMass",unit:"kg",field:"WTQuantityType.fatFreeMassSegment",metadata:["ZPOSITION":"2"]),
            Extractor.value("76.81",metric:"quantity.fatFreeMass",unit:"kg",field:"WTQuantityType.fatFreeMass",metadata:["ZPOSITION":"6"])])
        XCTAssertEqual(HealthPublisher.project([mixed]).first?.value,76.81)

        // Body-composition metrics fail closed on wrist/limb/torso positions.
        for pos in ["1","2","3","10","11","12"] {
            let ffm=record(id:"ffm"+pos,values:[Extractor.value("70",metric:"quantity.fatFreeMass",unit:"kg",field:"WTQuantityType.fatFreeMass",metadata:["ZPOSITION":pos])],position:pos)
            let fat=record(id:"fat"+pos,values:[Extractor.value("24",metric:"quantity.fatMassPercentage",unit:"%",field:"WTQuantityType.fatMassPercentage",metadata:["ZPOSITION":pos])],position:pos)
            let wt=record(id:"wt"+pos,values:[Extractor.value("80",metric:"quantity.weight",unit:"kg",field:"WTQuantityType.weight",metadata:["ZPOSITION":pos])],position:pos)
            let bmi=record(id:"bmi"+pos,values:[Extractor.value("24",metric:"quantity.bmi",unit:"kg/m²",field:"WTQuantityType.bmi",metadata:["ZPOSITION":pos])],position:pos)
            XCTAssertTrue(HealthPublisher.project([ffm,fat,wt,bmi]).isEmpty)
        }

        // Non-body-composition readings keep working across wearable, cuff, and BeamO positions.
        let measureVitals=record(model:71,database:"Measure",id:"vitals",start:t3,values:[
            Extractor.value("68",metric:"quantity.heartRate",unit:"bpm",field:"ZHEARTRATE",metadata:["ZPOSITION":"30"]),
            Extractor.value("98",metric:"quantity.oxygenSaturation",unit:"%",field:"ZSP02",metadata:["ZPOSITION":"1"]),
            Extractor.value("122",metric:"quantity.bloodPressureSystolic",unit:"mmHg",field:"ZSYS",metadata:["ZPOSITION":"3"]),
            Extractor.value("78",metric:"quantity.bloodPressureDiastolic",unit:"mmHg",field:"ZDIA",metadata:["ZPOSITION":"3"])])
        let wristTemp=record(model:71,database:"WTHealth",id:"temp",start:t3,values:[
            Extractor.value("36.7",metric:"quantity.bodyTemperature",unit:"°C",field:"WTQuantityType.bodyTemperature",metadata:["ZPOSITION":"1"])],position:"1")
        let vitalsOut=HealthPublisher.project([measureVitals,wristTemp])
        XCTAssertEqual(Set(vitalsOut.map(\.metric)),[.heartRate,.oxygenSaturation,.bloodPressure,.bodyTemperature])
        for row in vitalsOut {
            XCTAssertEqual(row.id,stableID(["17",row.metric.rawValue,String(row.start),String(row.end),"0"]))
        }

        // Reconciling Measure (no ZPOSITION) and WTHealth (ZPOSITION 6) preserves the existing "0"-slot ID.
        let fromMeasure=record(database:"Measure",id:"m-fat",start:t1,values:[Extractor.value("24.0",metric:"quantity.fatMassPercentage",unit:"%",field:"ZFATMASSPERCENTAGE")])
        let fromHealth=record(database:"WTHealth",id:"h-fat",start:t1,values:[Extractor.value("24.5",metric:"quantity.fatMassPercentage",unit:"%",field:"WTQuantityType.fatMassPercentage",metadata:["ZPOSITION":"6"])],position:"6")
        let measureOnly=HealthPublisher.project([fromMeasure])
        let reconciled=HealthPublisher.project([fromMeasure,fromHealth])
        XCTAssertEqual(reconciled.count,1)
        XCTAssertEqual(reconciled[0].value,0.245,accuracy:1e-9)
        XCTAssertEqual(reconciled[0].id,measureOnly[0].id)
    }
}
